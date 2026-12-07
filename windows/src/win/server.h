// The network side of Halcyon Link: listening sockets, the connections on them, pairing,
// and the mDNS advertisement. All protocol decisions live in core/peer.cpp; this file
// only moves bytes and enforces who may connect at all.
#pragma once

#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "../core/bytes.h"
#include "../core/proto.h"

namespace hl {

class KeyStore;

/// What the server streams to Macs, supplied by the app. Called on the network thread.
class LinkSource {
public:
    virtual ~LinkSource() = default;

    virtual std::string info_message() = 0;
    /// A validated `set` from a paired Mac.
    virtual void command(const proto::SetCommand& command) = 0;
    /// What at least one connected Mac is watching right now.
    virtual void demand_changed(const proto::Subscriptions& any) = 0;

    /// Latest message and its revision. `out` is only filled when the revision differs from `seen`.
    virtual uint64_t stats_message(uint64_t seen, std::string& out) = 0;
    virtual uint64_t procs_message(uint64_t seen, std::string& out) = 0;

    /// Changes whenever anything in the mixer (Windows or Sonar) changes.
    virtual uint64_t mixer_revision() = 0;
    /// The `audio` message for one Mac. `wants_icon(id)` is true the first time that Mac is
    /// told about a session. `more` is set when some icons had to wait for the next message.
    /// `listed` receives the session ids in the message.
    virtual std::string audio_message(const std::function<bool(const std::string&)>& wants_icon, bool& more,
                                      std::vector<std::string>& listed) = 0;
    /// False when there is nothing worth sending.
    virtual bool levels_message(std::string& out) = 0;
    /// The `claude` message, like `stats_message`. A PC that doesn't share sends nothing.
    virtual uint64_t claude_message(uint64_t seen, std::string& out) {
        (void)out;
        return seen;
    }
};

struct LinkStatus {
    enum class Pair { Closed, Waiting, EnterCode, Checking, Done, Failed };
    struct Session {
        std::string fingerprint;
        std::string address;
    };

    bool listening = false;
    uint16_t port = 0;
    bool advertised = false;
    Pair pair = Pair::Closed;
    uint64_t pair_closes_at = 0;  // on the now_ms() clock
    std::string pair_mac;         // the name the Mac gave
    std::string pair_note;        // why the last attempt failed
    int code_tries_left = 0;
    std::vector<Session> sessions;
    uint64_t revision = 0;
};

struct ServerOptions {
    uint16_t port = proto::kDefaultPort;
    /// Tests: listen on 127.0.0.1 only and skip the advertisement.
    bool loopback_only = false;
};

class Server {
public:
    Server(KeyStore& keys, LinkSource& source);
    ~Server();
    Server(const Server&) = delete;
    Server& operator=(const Server&) = delete;

    void start(const ServerOptions& options, std::function<void()> on_change);
    void stop();

    /// There is something new to stream.
    void wake();

    void open_pairing();
    void close_pairing();
    void submit_code(const std::string& digits);
    /// Forget a Mac: its session ends now and it can't come back without pairing again.
    void revoke(const Bytes& mac_key);

    LinkStatus status() const;

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

}  // namespace hl
