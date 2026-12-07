// One connection from a Mac, as a state machine with no I/O of its own.
//
// The network layer feeds it bytes and a clock and drains its outbox; the app answers the
// few questions it asks through PeerHost. Because nothing here touches a socket, the whole
// protocol can be unit-tested and fuzzed byte by byte.
//
// The rules it enforces (docs/PC_LINK.md):
//  - Before the session only `hello` or the pairing messages are accepted, each exactly
//    where the exchange expects it. Anything else ends the connection.
//  - A Mac that is not in the paired list is turned away before any key agreement runs.
//  - Nothing but `info` is sent, and no command is read, until the Mac's first sealed
//    frame has opened. That frame is the proof that it holds its paired key.
//  - In a session only `sub`, `ping` and `set` do anything; `set` is validated here and
//    again by the app against what it actually lists.
#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <unordered_set>

#include "bytes.h"
#include "crypto.h"
#include "frame.h"
#include "proto.h"

namespace hl {

class Peer;

enum class PairEnd {
    Paired,          // both proofs checked: save the Mac
    WrongCode,       // the typed code was wrong (either half)
    CancelledByMac,
    TimedOut,
    Disconnected,
    Aborted,         // cancelled on the PC, or the Mac broke the protocol
};

class PeerHost {
public:
    virtual ~PeerHost() = default;

    virtual const crypto::PrivateKey& identity() = 0;
    virtual std::string pc_name() = 0;
    /// The `info` message, sent as the first sealed frame of every session.
    virtual std::string info_message() = 0;
    virtual bool is_paired(ByteView mac_public_key) = 0;

    /// A Mac wants to pair. Accept gives this peer the pairing slot until pairing_ended.
    virtual proto::PairingGate::Answer pairing_request(Peer& peer) = 0;
    /// The exchange is ready for the person to type the Mac's code.
    virtual void pairing_ready(Peer& peer) = 0;
    /// Called exactly once per accepted request. On Paired, store peer.mac_key().
    virtual void pairing_ended(Peer& peer, PairEnd how) = 0;

    /// The Mac proved its identity; the session is live.
    virtual void session_started(Peer& peer) = 0;
    virtual void subscriptions_changed(Peer& peer) = 0;
    virtual void command(Peer& peer, const proto::SetCommand& command) = 0;
};

class Peer {
public:
    enum class State {
        AwaitHello,
        PairAwaitNonce,
        PairAwaitCode,
        PairAwaitConfirm,
        AwaitFirstSealed,
        Session,
        Closed,
    };
    enum class CodeResult { NotWaiting, Mismatch, MismatchFinal, Accepted };

    Peer(PeerHost& host, uint64_t now_ms);
    Peer(const Peer&) = delete;
    Peer& operator=(const Peer&) = delete;

    // Network side.
    void receive(ByteView bytes, uint64_t now_ms);
    void tick(uint64_t now_ms);
    /// The socket closed or failed.
    void connection_lost();
    /// Bytes to write. The network layer erases what it has sent.
    Bytes& outbox() { return outbox_; }

    // App side.
    /// The 12 digits typed on the PC. The first six are checked here; the last six are
    /// proven to the Mac, which answers whether they were right.
    CodeResult submit_pairing_code(std::string_view digits, uint64_t now_ms);
    /// Pairing was cancelled on the PC (window closed).
    void cancel_pairing();
    /// Seals and queues one message. False when there is no session or the message is
    /// too big for the Mac to accept.
    bool send(std::string_view json);
    /// Ends the connection now and drops anything not yet written.
    void close();

    State state() const { return state_; }
    bool closed() const { return state_ == State::Closed; }
    bool in_session() const { return state_ == State::Session; }
    bool pairing() const { return pairing_active_; }
    /// The connection ended in a way that counts against its address.
    bool auth_failed() const { return auth_failed_; }
    const Bytes& mac_key() const { return mac_key_; }
    const std::string& mac_name() const { return mac_name_; }
    const proto::Subscriptions& subscriptions() const { return subs_; }

    /// App icons are sent once per connection. Returns true the first time an id is seen.
    bool claim_icon(const std::string& session_id) { return icons_sent_.insert(session_id).second; }
    template <typename Keep>
    void forget_icons_except(Keep&& keep) {
        std::erase_if(icons_sent_, [&](const std::string& id) { return !keep(id); });
    }

    /// Free for the app to use, e.g. to remember what it last sent this Mac.
    uint64_t audio_revision_sent = 0;
    bool audio_owed = false;

private:
    void on_frame(ByteView frame, uint64_t now_ms);
    void on_plain(const json::Value& message, uint64_t now_ms);
    void on_hello(const json::Value& message, uint64_t now_ms);
    void on_pair_hello(const json::Value& message, uint64_t now_ms);
    void on_pair_nonce(const json::Value& message, uint64_t now_ms);
    void on_pair_confirm(const json::Value& message);
    void on_sealed(ByteView frame, uint64_t now_ms);
    void on_session_message(const json::Value& message);

    void send_plain(std::string_view json);
    void send_sealed(std::string_view json);
    /// Says why (when there is a code) and stops reading. What is queued still goes out.
    void reject(std::string_view error_code, bool counts_as_auth_failure);
    void end_pairing(PairEnd how);
    void finish();

    PeerHost& host_;
    State state_ = State::AwaitHello;
    FrameDecoder decoder_{proto::kMaxFrameFromMac};
    Bytes outbox_;
    uint64_t deadline_ = 0;
    bool auth_failed_ = false;

    Bytes mac_key_;
    std::string mac_name_;

    // Pairing.
    bool pairing_active_ = false;
    Bytes pc_nonce_;
    crypto::Key32 pair_transcript_{};
    std::string pair_check_;
    crypto::Key32 expected_confirm_{};
    int check_attempts_ = 0;

    // Session.
    crypto::Aead seal_;
    crypto::Aead open_;
    uint64_t send_counter_ = 0;
    uint64_t receive_counter_ = 0;
    proto::Subscriptions subs_;
    uint64_t last_frame_ = 0;
    uint64_t bucket_time_ = 0;
    int64_t bucket_millitokens_ = 0;
    std::unordered_set<std::string> icons_sent_;
};

}  // namespace hl
