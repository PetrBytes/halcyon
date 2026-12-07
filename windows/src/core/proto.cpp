#include "proto.h"

#include <algorithm>
#include <cstdio>

namespace hl::proto {

namespace {
constexpr std::string_view kPairLabel = "halcyon-pair";
constexpr std::string_view kPairPCLabel = "halcyon-pair-pc";
constexpr std::string_view kPairMacLabel = "halcyon-pair-mac";
constexpr std::string_view kSessionLabel = "halcyon-link-v1";
constexpr std::string_view kKeysInfo = "halcyon-link-v1 keys";

double clamp(double v, double lo, double hi) { return v < lo ? lo : v > hi ? hi : v; }
}  // namespace

std::string fingerprint(ByteView public_key) {
    Key32 digest = crypto::sha256(public_key);
    return to_hex(ByteView(digest.data(), 4));
}

Key32 pair_commitment(ByteView pc_nonce, ByteView pc_key, ByteView mac_key) {
    Bytes data;
    data.reserve(pc_key.size() + mac_key.size());
    append(data, pc_key);
    append(data, mac_key);
    return crypto::hmac_sha256(pc_nonce, data);
}

Key32 pair_transcript(ByteView mac_key, ByteView pc_key, ByteView mac_nonce, ByteView pc_nonce) {
    Bytes data;
    append(data, kPairLabel);
    append(data, mac_key);
    append(data, pc_key);
    append(data, mac_nonce);
    append(data, pc_nonce);
    return crypto::sha256(data);
}

std::string pair_check(const Key32& t) {
    uint32_t value = uint32_t(t[0]) << 24 | uint32_t(t[1]) << 16 | uint32_t(t[2]) << 8 | uint32_t(t[3]);
    char digits[8];
    std::snprintf(digits, sizeof digits, "%06u", static_cast<unsigned>(value % 1'000'000u));
    return digits;
}

Key32 pair_confirm(const Key32& transcript, Side side, std::string_view secret_digits) {
    Bytes data;
    append(data, side == Side::PC ? kPairPCLabel : kPairMacLabel);
    append(data, secret_digits);
    return crypto::hmac_sha256(transcript, data);
}

SessionKeys session_keys(const Key32& ee, const Key32& es, const Key32& se, ByteView mac_static,
                         ByteView mac_ephemeral, ByteView pc_static, ByteView pc_ephemeral) {
    Bytes transcript_input;
    append(transcript_input, kSessionLabel);
    append(transcript_input, mac_static);
    append(transcript_input, mac_ephemeral);
    append(transcript_input, pc_static);
    append(transcript_input, pc_ephemeral);
    Key32 transcript = crypto::sha256(transcript_input);

    Bytes ikm;
    ikm.reserve(96);
    append(ikm, ee);
    append(ikm, es);
    append(ikm, se);
    Bytes okm = crypto::hkdf_sha256(ikm, transcript, view(kKeysInfo), 64);
    secure_zero(ikm.data(), ikm.size());

    SessionKeys keys;
    std::copy(okm.begin(), okm.begin() + 32, keys.mac_to_pc.begin());
    std::copy(okm.begin() + 32, okm.end(), keys.pc_to_mac.begin());
    secure_zero(okm.data(), okm.size());
    return keys;
}

std::string error_message(std::string_view code) {
    json::Writer w;
    w.begin_object().field("t", "error").field("code", code).end_object();
    return w.take();
}

std::string pair_cancel_message(std::string_view code) {
    json::Writer w;
    w.begin_object().field("t", "pair-cancel").field("code", code).end_object();
    return w.take();
}

Subscriptions parse_sub(const json::Value& m) {
    Subscriptions s;
    s.stats = m.bool_at("stats").value_or(false);
    s.procs = m.bool_at("procs").value_or(false);
    s.audio = m.bool_at("audio").value_or(false);
    s.levels = m.bool_at("levels").value_or(false);
    s.claude = m.bool_at("claude").value_or(false);
    double every = m.number_at("every").value_or(1);
    s.every = every >= 1 && every <= 10 ? static_cast<int>(every) : (every > 10 ? 10 : 1);
    return s;
}

std::optional<SetCommand> parse_set(const json::Value& m) {
    const std::string* target = m.string_at("target");
    if (!target) return std::nullopt;
    SetCommand c;
    if (*target == "session") c.target = SetCommand::Target::Session;
    else if (*target == "device") c.target = SetCommand::Target::Device;
    else if (*target == "sonar") c.target = SetCommand::Target::Sonar;
    else if (*target == "chatmix") c.target = SetCommand::Target::ChatMix;
    else return std::nullopt;

    if (c.target == SetCommand::Target::ChatMix) {
        auto value = m.number_at("value");
        if (!value) return std::nullopt;
        c.value = clamp(*value, -1.0, 1.0);
        return c;
    }

    const std::string* id = m.string_at("id");
    if (!id || id->empty() || id->size() > 64) return std::nullopt;
    // Ids are opaque tokens the PC made up. Anything else can't be one of ours.
    for (char ch : *id) {
        bool ok = (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') ||
                  ch == '-' || ch == '_' || ch == '.';
        if (!ok) return std::nullopt;
    }
    c.id = *id;
    if (auto volume = m.number_at("volume")) c.volume = clamp(*volume, 0.0, 1.0);
    c.muted = m.bool_at("muted");
    if (c.target == SetCommand::Target::Device) c.make_default = m.bool_at("default").value_or(false);
    if (!c.volume && !c.muted && !c.make_default) return std::nullopt;
    return c;
}

std::string clean_name(std::string_view raw, std::string_view fallback, size_t max_chars) {
    std::string out;
    if (valid_utf8(raw)) {
        size_t chars = 0;
        for (size_t i = 0; i < raw.size() && chars < max_chars;) {
            unsigned char c = static_cast<unsigned char>(raw[i]);
            size_t len = c < 0x80 ? 1 : (c & 0xE0) == 0xC0 ? 2 : (c & 0xF0) == 0xE0 ? 3 : 4;
            bool control = c < 0x20 || c == 0x7F;
            // C1 controls (U+0080..U+009F) and the line and paragraph separators.
            if (len == 2 && c == 0xC2 && static_cast<unsigned char>(raw[i + 1]) < 0xA0) control = true;
            if (len == 3 && c == 0xE2 && static_cast<unsigned char>(raw[i + 1]) == 0x80 &&
                (static_cast<unsigned char>(raw[i + 2]) == 0xA8 || static_cast<unsigned char>(raw[i + 2]) == 0xA9))
                control = true;
            if (!control) {
                out.append(raw.substr(i, len));
                chars++;
            }
            i += len;
        }
    }
    size_t first = out.find_first_not_of(' ');
    size_t last = out.find_last_not_of(' ');
    if (first == std::string::npos) return std::string(fallback);
    return out.substr(first, last - first + 1);
}

// MARK: PairingGate

void PairingGate::open(uint64_t now_ms) {
    opened_ = true;
    opened_at_ = now_ms;
    used_ = 0;
}

void PairingGate::close() {
    opened_ = false;
    used_ = 0;
}

bool PairingGate::is_open(uint64_t now_ms) const {
    return opened_ && now_ms - opened_at_ < kPairWindowLifetime;
}

uint64_t PairingGate::remaining(uint64_t now_ms) const {
    if (!is_open(now_ms)) return 0;
    return kPairWindowLifetime - (now_ms - opened_at_);
}

PairingGate::Answer PairingGate::request(const void* who, uint64_t now_ms) {
    if (!is_open(now_ms)) return Answer::NotPairing;
    if (holder_ != nullptr) return Answer::Busy;
    if (used_ >= kPairExchangesPerWindow) return Answer::NotPairing;
    used_++;
    holder_ = who;
    return Answer::Accept;
}

void PairingGate::release(const void* who) {
    if (holder_ == who) holder_ = nullptr;
}

// MARK: AbuseLimiter

void AbuseLimiter::prune(uint64_t now_ms) {
    if (entries_.size() < kMaxTracked) return;
    // Drop what no longer matters; if every entry still matters, drop the stalest idle one.
    for (auto it = entries_.begin(); it != entries_.end();) {
        const Entry& e = it->second;
        bool idle = e.open == 0 && e.blocked_until <= now_ms && now_ms - e.last_seen > kFailureWindow;
        it = idle ? entries_.erase(it) : std::next(it);
    }
    while (entries_.size() >= kMaxTracked) {
        auto victim = entries_.end();
        for (auto it = entries_.begin(); it != entries_.end(); ++it) {
            if (it->second.open != 0) continue;
            if (victim == entries_.end() || it->second.last_seen < victim->second.last_seen) victim = it;
        }
        if (victim == entries_.end()) break;
        entries_.erase(victim);
    }
}

bool AbuseLimiter::blocked(const std::string& address, uint64_t now_ms) const {
    auto it = entries_.find(address);
    return it != entries_.end() && it->second.blocked_until > now_ms;
}

bool AbuseLimiter::admit(const std::string& address, uint64_t now_ms) {
    if (now_ms - total_window_start_ >= kWindow) {
        total_window_start_ = now_ms;
        recent_total_ = 0;
    }
    // Count every attempt against the global window, including the ones turned away, so a
    // flood can't hide behind many addresses.
    recent_total_++;
    if (recent_total_ > kNewTotal) return false;
    if (open_total_ >= kMaxConnections) return false;

    auto it = entries_.find(address);
    if (it == entries_.end()) {
        prune(now_ms);
        if (entries_.size() >= kMaxTracked) return false;
        it = entries_.emplace(address, Entry{}).first;
        it->second.window_start = now_ms;
    }
    Entry& e = it->second;
    e.last_seen = now_ms;
    if (e.blocked_until > now_ms) return false;
    if (now_ms - e.window_start >= kWindow) {
        e.window_start = now_ms;
        e.recent = 0;
    }
    e.recent++;
    if (e.recent > kNewPerAddress) return false;
    if (e.open >= kMaxPerAddress) return false;
    e.open++;
    open_total_++;
    return true;
}

void AbuseLimiter::closed(const std::string& address) {
    auto it = entries_.find(address);
    if (it != entries_.end() && it->second.open > 0) it->second.open--;
    if (open_total_ > 0) open_total_--;
}

void AbuseLimiter::auth_failed(const std::string& address, uint64_t now_ms) {
    auto it = entries_.find(address);
    if (it == entries_.end()) return;
    Entry& e = it->second;
    e.last_seen = now_ms;
    if (e.failures == 0 || now_ms - e.first_failure > kFailureWindow) {
        e.failures = 0;
        e.first_failure = now_ms;
    }
    e.failures++;
    if (e.failures >= kFailuresToBlock) {
        e.blocked_until = now_ms + e.next_block;
        e.next_block = std::min<uint64_t>(e.next_block * 2, kMaxBlock);
        e.failures = 0;
    }
}

void AbuseLimiter::auth_ok(const std::string& address) {
    auto it = entries_.find(address);
    if (it == entries_.end()) return;
    it->second.failures = 0;
    it->second.blocked_until = 0;
    it->second.next_block = kFirstBlock;
}

void AbuseLimiter::clear_blocks() {
    for (auto& [address, e] : entries_) {
        e.failures = 0;
        e.blocked_until = 0;
        e.next_block = kFirstBlock;
    }
}

}  // namespace hl::proto
