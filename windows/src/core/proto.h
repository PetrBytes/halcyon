// Halcyon Link protocol v1: the pure parts (docs/PC_LINK.md). No sockets, no clocks,
// no Windows. Everything here is covered by the shared test vectors.
#pragma once

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <string_view>

#include "bytes.h"
#include "crypto.h"
#include "json.h"

namespace hl::proto {

constexpr int kVersion = 1;
constexpr uint16_t kDefaultPort = 47110;
constexpr char kServiceType[] = "_halcyonlink._tcp";

/// Everything a Mac may send fits in 4 KiB. Checked on the header, before buffering.
constexpr size_t kMaxFrameFromMac = 4 * 1024;
/// What the Mac accepts from us once the session is up. We stay well under it.
constexpr size_t kMaxFrameToMac = 1024 * 1024;
constexpr size_t kNonceSize = 16;
constexpr size_t kMaxNameBytes = 128;

// Deadlines, in milliseconds.
constexpr uint64_t kHelloDeadline = 3'000;
constexpr uint64_t kFirstSealedDeadline = 5'000;
constexpr uint64_t kSessionIdle = 30'000;
constexpr uint64_t kPairStepDeadline = 10'000;
constexpr uint64_t kPairCodeDeadline = 120'000;
constexpr uint64_t kPairConfirmDeadline = 15'000;
constexpr uint64_t kPairWindowLifetime = 300'000;
constexpr int kPairExchangesPerWindow = 3;
constexpr int kPairCheckAttempts = 3;
constexpr int kSessionFramesPerSecond = 200;

using crypto::Key32;

/// First 4 bytes of SHA-256(public key), lowercase hex.
std::string fingerprint(ByteView public_key);

// Pairing.
Key32 pair_commitment(ByteView pc_nonce, ByteView pc_key, ByteView mac_key);
Key32 pair_transcript(ByteView mac_key, ByteView pc_key, ByteView mac_nonce, ByteView pc_nonce);
/// The 6 digits both sides derive from the transcript.
std::string pair_check(const Key32& transcript);
enum class Side { PC, Mac };
Key32 pair_confirm(const Key32& transcript, Side side, std::string_view secret_digits);

// Session.
struct SessionKeys {
    Key32 mac_to_pc{};
    Key32 pc_to_mac{};
};
SessionKeys session_keys(const Key32& ee, const Key32& es, const Key32& se, ByteView mac_static,
                         ByteView mac_ephemeral, ByteView pc_static, ByteView pc_ephemeral);

// Messages the PC sends before the session exists.
std::string error_message(std::string_view code);
std::string pair_cancel_message(std::string_view code);

/// What a Mac asks to have streamed.
struct Subscriptions {
    bool stats = false, procs = false, audio = false, levels = false;
    /// Claude Code usage, sent only when this PC's owner turned sharing on.
    bool claude = false;
    /// Seconds between `stats` messages, 1...10 (procs: twice that, at least 2). A Mac on a
    /// slow link asks for fewer.
    int every = 1;
    bool any() const { return stats || procs || audio || levels || claude; }
    bool operator==(const Subscriptions&) const = default;
};
Subscriptions parse_sub(const json::Value& message);

/// The only command a Mac can give. Parsing clamps and validates; the app then checks
/// that `id` names something it currently lists.
struct SetCommand {
    enum class Target { Session, Device, Sonar, ChatMix };
    Target target = Target::Session;
    std::string id;
    std::optional<double> volume;  // 0...1
    std::optional<bool> muted;
    std::optional<double> value;   // ChatMix, -1...1
    bool make_default = false;     // Device only
};
std::optional<SetCommand> parse_set(const json::Value& message);

/// A peer-supplied name made safe to show: valid UTF-8, no control characters, trimmed,
/// at most `max_chars` characters. Empty input gives `fallback`.
std::string clean_name(std::string_view raw, std::string_view fallback, size_t max_chars = 64);

/// The "Pair a Mac" window as the protocol sees it: open for five minutes, one exchange
/// at a time, three exchanges per opening.
class PairingGate {
public:
    enum class Answer { Accept, NotPairing, Busy };

    void open(uint64_t now_ms);
    void close();
    bool is_open(uint64_t now_ms) const;
    /// Milliseconds until the window closes itself (0 when closed).
    uint64_t remaining(uint64_t now_ms) const;
    /// A Mac asks to start an exchange. Accept hands `who` the single slot.
    Answer request(const void* who, uint64_t now_ms);
    void release(const void* who);
    const void* holder() const { return holder_; }
    /// True when this opening has used all its exchanges and none is running.
    bool exhausted() const { return opened_ && used_ >= kPairExchangesPerWindow && holder_ == nullptr; }
    int exchanges_used() const { return used_; }

private:
    bool opened_ = false;
    uint64_t opened_at_ = 0;
    int used_ = 0;
    const void* holder_ = nullptr;
};

/// Connection and failure limits, per address and overall. Pure bookkeeping: the caller
/// supplies the time and the address as text.
class AbuseLimiter {
public:
    static constexpr int kMaxConnections = 8;
    static constexpr int kMaxPerAddress = 2;
    static constexpr int kNewPerAddress = 6;   // per window
    static constexpr int kNewTotal = 30;       // per window
    static constexpr uint64_t kWindow = 10'000;
    static constexpr int kFailuresToBlock = 5;
    static constexpr uint64_t kFailureWindow = 60'000;
    static constexpr uint64_t kFirstBlock = 60'000;
    static constexpr uint64_t kMaxBlock = 900'000;
    static constexpr size_t kMaxTracked = 512;

    /// Should this new connection be kept? When true the caller must call `closed` later.
    bool admit(const std::string& address, uint64_t now_ms);
    void closed(const std::string& address);
    void auth_failed(const std::string& address, uint64_t now_ms);
    void auth_ok(const std::string& address);
    /// The owner is at the PC asking to pair: forget every block.
    void clear_blocks();
    bool blocked(const std::string& address, uint64_t now_ms) const;
    int open_connections() const { return open_total_; }

private:
    struct Entry {
        int open = 0;
        int recent = 0;            // new connections in the current window
        uint64_t window_start = 0;
        int failures = 0;
        uint64_t first_failure = 0;
        uint64_t blocked_until = 0;
        uint64_t next_block = kFirstBlock;
        uint64_t last_seen = 0;
    };
    void prune(uint64_t now_ms);

    std::map<std::string, Entry> entries_;
    int open_total_ = 0;
    int recent_total_ = 0;
    uint64_t total_window_start_ = 0;
};

}  // namespace hl::proto
