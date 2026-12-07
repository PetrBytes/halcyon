#include "peer.h"

#include <algorithm>

namespace hl {

using proto::PairingGate;
using proto::Side;

namespace {

/// If a Mac stops reading, its queue is dropped along with the connection.
constexpr size_t kOutboxLimit = 4 * 1024 * 1024;
constexpr json::Limits kPlainLimits{4, 32};
constexpr json::Limits kSessionLimits{6, 128};

/// A base64 member that must decode to exactly `size` bytes.
bool decode_fixed(const json::Value& m, std::string_view key, size_t size, Bytes& out) {
    const std::string* text = m.string_at(key);
    return text && base64_decode(*text, out, size) && out.size() == size;
}

bool all_digits(std::string_view s) {
    return std::all_of(s.begin(), s.end(), [](char c) { return c >= '0' && c <= '9'; });
}

}  // namespace

Peer::Peer(PeerHost& host, uint64_t now_ms) : host_(host), deadline_(now_ms + proto::kHelloDeadline) {}

// MARK: Network side

void Peer::receive(ByteView bytes, uint64_t now_ms) {
    if (closed()) return;
    auto status = decoder_.feed(bytes, [&](ByteView frame) {
        on_frame(frame, now_ms);
        return !closed();
    });
    if (status != FrameDecoder::Status::Ok && !closed()) {
        // A zero or oversized length: nothing after it can be trusted.
        reject("bad-request", state_ != State::Session);
    }
}

void Peer::tick(uint64_t now_ms) {
    if (closed()) return;
    if (state_ == State::Session) {
        if (now_ms - last_frame_ >= proto::kSessionIdle) finish();
        return;
    }
    if (now_ms < deadline_) return;
    switch (state_) {
    case State::PairAwaitCode:
        send_plain(proto::pair_cancel_message("timeout"));
        end_pairing(PairEnd::TimedOut);
        break;
    case State::PairAwaitNonce:
    case State::PairAwaitConfirm:
        end_pairing(PairEnd::TimedOut);
        break;
    default:
        // Connected and never said hello, or said hello and never proved its key.
        auth_failed_ = true;
        finish();
        break;
    }
}

void Peer::connection_lost() {
    if (closed()) return;
    outbox_.clear();
    if (state_ == State::AwaitFirstSealed) auth_failed_ = true;
    if (pairing_active_) end_pairing(PairEnd::Disconnected);
    else finish();
}

void Peer::close() {
    outbox_.clear();
    if (closed()) return;
    if (pairing_active_) end_pairing(PairEnd::Aborted);
    else finish();
}

void Peer::finish() {
    state_ = State::Closed;
    subs_ = {};
}

void Peer::end_pairing(PairEnd how) {
    bool was_active = pairing_active_;
    pairing_active_ = false;
    secure_zero(pair_transcript_.data(), pair_transcript_.size());
    secure_zero(expected_confirm_.data(), expected_confirm_.size());
    finish();
    if (was_active) host_.pairing_ended(*this, how);
}

void Peer::reject(std::string_view error_code, bool counts_as_auth_failure) {
    if (closed()) return;
    if (counts_as_auth_failure) auth_failed_ = true;
    // Errors are plain text, so they only make sense before the first sealed frame.
    bool plain = state_ != State::Session && state_ != State::AwaitFirstSealed;
    if (plain && !error_code.empty()) send_plain(proto::error_message(error_code));
    if (pairing_active_) end_pairing(PairEnd::Aborted);
    else finish();
}

void Peer::send_plain(std::string_view json) { FrameDecoder::encode_into(outbox_, view(json)); }

void Peer::send_sealed(std::string_view json) {
    Bytes sealed = seal_.seal(send_counter_++, view(json));
    FrameDecoder::encode_into(outbox_, sealed);
    if (outbox_.size() > kOutboxLimit) {
        outbox_.clear();
        finish();
    }
}

bool Peer::send(std::string_view json) {
    if (state_ != State::Session) return false;
    if (json.size() + crypto::kTagSize > proto::kMaxFrameToMac) return false;
    send_sealed(json);
    return !closed();
}

// MARK: Before the session

void Peer::on_frame(ByteView frame, uint64_t now_ms) {
    switch (state_) {
    case State::AwaitFirstSealed:
    case State::Session:
        on_sealed(frame, now_ms);
        return;
    case State::Closed:
        return;
    default:
        break;
    }
    json::Value message;
    if (!json::parse(text(frame), message, kPlainLimits)) {
        reject("bad-request", true);
        return;
    }
    on_plain(message, now_ms);
}

void Peer::on_plain(const json::Value& m, uint64_t now_ms) {
    const std::string* type = m.string_at("t");
    if (!type) {
        reject("bad-request", true);
        return;
    }
    if (*type == "pair-cancel") {
        if (!pairing_active_) {
            reject("bad-request", true);
            return;
        }
        // Only after our proof went out can the Mac know that the typed code was wrong.
        const std::string* code = m.string_at("code");
        bool wrong = state_ == State::PairAwaitConfirm && code && *code == "wrong-code";
        end_pairing(wrong ? PairEnd::WrongCode : PairEnd::CancelledByMac);
        return;
    }
    switch (state_) {
    case State::AwaitHello:
        if (*type == "hello") on_hello(m, now_ms);
        else if (*type == "pair-hello") on_pair_hello(m, now_ms);
        else reject("bad-request", true);
        return;
    case State::PairAwaitNonce:
        if (*type == "pair-nonce") on_pair_nonce(m, now_ms);
        else reject("bad-request", true);
        return;
    case State::PairAwaitConfirm:
        if (*type == "pair-confirm") on_pair_confirm(m);
        else reject("bad-request", true);
        return;
    default:
        // PairAwaitCode: the Mac has nothing to say while the person types.
        reject("bad-request", true);
        return;
    }
}

void Peer::on_hello(const json::Value& m, uint64_t now_ms) {
    auto version = m.number_at("v");
    if (!version || *version != proto::kVersion) {
        reject("version", false);
        return;
    }
    Bytes mac_static, mac_ephemeral;
    if (!decode_fixed(m, "id", crypto::kPublicKeySize, mac_static) ||
        !decode_fixed(m, "e", crypto::kPublicKeySize, mac_ephemeral)) {
        reject("bad-request", true);
        return;
    }
    // A Mac that was never paired, or was removed, stops here: before any key agreement.
    if (!host_.is_paired(mac_static)) {
        reject("unknown-device", true);
        return;
    }

    const crypto::PrivateKey& identity = host_.identity();
    auto ephemeral = crypto::PrivateKey::generate();
    if (!identity.valid() || !ephemeral) {
        reject("", false);
        return;
    }
    auto ee = ephemeral->shared_secret(mac_ephemeral);
    auto es = identity.shared_secret(mac_ephemeral);
    auto se = ephemeral->shared_secret(mac_static);
    if (!ee || !es || !se) {
        reject("bad-request", true);  // a key that is not a point on the curve
        return;
    }
    const Bytes& pc_static = identity.public_key();
    const Bytes& pc_ephemeral = ephemeral->public_key();
    proto::SessionKeys keys =
        proto::session_keys(*ee, *es, *se, mac_static, mac_ephemeral, pc_static, pc_ephemeral);
    secure_zero(ee->data(), ee->size());
    secure_zero(es->data(), es->size());
    secure_zero(se->data(), se->size());
    open_ = crypto::Aead(keys.mac_to_pc);
    seal_ = crypto::Aead(keys.pc_to_mac);
    secure_zero(&keys, sizeof keys);
    if (!open_.valid() || !seal_.valid()) {
        reject("", false);
        return;
    }

    mac_key_ = std::move(mac_static);
    json::Writer w;
    w.begin_object()
        .field("t", "hello")
        .field("v", proto::kVersion)
        .field("id", base64_encode(pc_static))
        .field("e", base64_encode(pc_ephemeral))
        .end_object();
    send_plain(w.str());
    state_ = State::AwaitFirstSealed;
    deadline_ = now_ms + proto::kFirstSealedDeadline;
    // `info` is the key confirmation: the Mac can only open it if we hold our identity key.
    // Nothing else is sent until the Mac's first sealed frame has proven the same of it.
    send_sealed(host_.info_message());
}

// MARK: Pairing

void Peer::on_pair_hello(const json::Value& m, uint64_t now_ms) {
    auto version = m.number_at("v");
    if (!version || *version != proto::kVersion) {
        reject("version", false);
        return;
    }
    Bytes mac_key;
    // Checked before the pairing window is asked about: a key that can't be one says nothing
    // about whether the window is open, and uses up none of its exchanges.
    if (!decode_fixed(m, "id", crypto::kPublicKeySize, mac_key) || !crypto::valid_public_key(mac_key)) {
        reject("bad-request", true);
        return;
    }
    const std::string* name = m.string_at("name");
    mac_key_ = std::move(mac_key);
    mac_name_ = proto::clean_name(name ? std::string_view(*name) : std::string_view(), "Mac");

    switch (host_.pairing_request(*this)) {
    case PairingGate::Answer::NotPairing:
        reject("not-pairing", false);
        return;
    case PairingGate::Answer::Busy:
        reject("busy", false);
        return;
    case PairingGate::Answer::Accept:
        break;
    }
    pairing_active_ = true;
    const crypto::PrivateKey& identity = host_.identity();
    if (!identity.valid()) {
        reject("bad-request", true);
        return;
    }
    const Bytes& pc_key = identity.public_key();
    pc_nonce_ = crypto::random_bytes(proto::kNonceSize);
    crypto::Key32 commitment = proto::pair_commitment(pc_nonce_, pc_key, mac_key_);
    json::Writer w;
    w.begin_object()
        .field("t", "pair-commit")
        .field("id", base64_encode(pc_key))
        .field("name", host_.pc_name())
        .field("c", base64_encode(commitment))
        .end_object();
    send_plain(w.str());
    state_ = State::PairAwaitNonce;
    deadline_ = now_ms + proto::kPairStepDeadline;
}

void Peer::on_pair_nonce(const json::Value& m, uint64_t now_ms) {
    Bytes mac_nonce;
    if (!decode_fixed(m, "n", proto::kNonceSize, mac_nonce)) {
        reject("bad-request", true);
        return;
    }
    const Bytes& pc_key = host_.identity().public_key();
    pair_transcript_ = proto::pair_transcript(mac_key_, pc_key, mac_nonce, pc_nonce_);
    pair_check_ = proto::pair_check(pair_transcript_);
    json::Writer w;
    w.begin_object().field("t", "pair-nonce").field("n", base64_encode(pc_nonce_)).end_object();
    send_plain(w.str());
    state_ = State::PairAwaitCode;
    deadline_ = now_ms + proto::kPairCodeDeadline;
    host_.pairing_ready(*this);
}

Peer::CodeResult Peer::submit_pairing_code(std::string_view digits, uint64_t now_ms) {
    if (state_ != State::PairAwaitCode) return CodeResult::NotWaiting;
    bool well_formed = digits.size() == 12 && all_digits(digits);
    if (!well_formed || digits.substr(0, 6) != pair_check_) {
        // The first half is public, so retyping it is harmless, but not forever.
        if (++check_attempts_ >= proto::kPairCheckAttempts) {
            send_plain(proto::pair_cancel_message("wrong-code"));
            end_pairing(PairEnd::WrongCode);
            return CodeResult::MismatchFinal;
        }
        return CodeResult::Mismatch;
    }
    // Our check passed, so the Mac we are talking to is the one whose screen was read.
    // Only now is the secret half used, once, and only as a MAC key input.
    std::string_view secret = digits.substr(6);
    crypto::Key32 proof = proto::pair_confirm(pair_transcript_, Side::PC, secret);
    expected_confirm_ = proto::pair_confirm(pair_transcript_, Side::Mac, secret);
    json::Writer w;
    w.begin_object().field("t", "pair-confirm").field("m", base64_encode(proof)).end_object();
    send_plain(w.str());
    state_ = State::PairAwaitConfirm;
    deadline_ = now_ms + proto::kPairConfirmDeadline;
    return CodeResult::Accepted;
}

void Peer::on_pair_confirm(const json::Value& m) {
    Bytes proof;
    if (!decode_fixed(m, "m", 32, proof) || !ct_equal(proof, expected_confirm_)) {
        auth_failed_ = true;
        send_plain(proto::pair_cancel_message("wrong-code"));
        end_pairing(PairEnd::WrongCode);
        return;
    }
    end_pairing(PairEnd::Paired);
}

void Peer::cancel_pairing() {
    if (!pairing_active_ || closed()) return;
    send_plain(proto::pair_cancel_message("cancelled"));
    end_pairing(PairEnd::Aborted);
}

// MARK: Session

void Peer::on_sealed(ByteView frame, uint64_t now_ms) {
    constexpr int64_t kBucketFull = int64_t(proto::kSessionFramesPerSecond) * 1000;
    bool first = state_ == State::AwaitFirstSealed;
    if (!first) {
        // Token bucket: a steady 200 frames a second, with a second's worth of burst.
        int64_t refill = static_cast<int64_t>(now_ms - bucket_time_) * proto::kSessionFramesPerSecond;
        bucket_millitokens_ = std::min(kBucketFull, bucket_millitokens_ + std::max<int64_t>(refill, 0));
        bucket_time_ = now_ms;
        if (bucket_millitokens_ < 1000) {
            finish();
            return;
        }
        bucket_millitokens_ -= 1000;
    }

    Bytes plain;
    if (!open_.open(receive_counter_, frame, plain)) {
        // Forged, corrupted, replayed or out of order. As a first frame it also means the
        // sender doesn't hold the Mac's key.
        if (first) auth_failed_ = true;
        finish();
        return;
    }
    receive_counter_++;
    last_frame_ = now_ms;
    if (first) {
        state_ = State::Session;
        bucket_time_ = now_ms;
        bucket_millitokens_ = kBucketFull;
        host_.session_started(*this);
        if (closed()) return;
    }

    json::Value message;
    if (!json::parse(text(plain), message, kSessionLimits)) {
        finish();
        return;
    }
    on_session_message(message);
}

void Peer::on_session_message(const json::Value& m) {
    const std::string* type = m.string_at("t");
    if (!type) {
        finish();
        return;
    }
    if (*type == "sub") {
        proto::Subscriptions wanted = proto::parse_sub(m);
        if (!(wanted == subs_)) {
            subs_ = wanted;
            host_.subscriptions_changed(*this);
        }
    } else if (*type == "ping") {
        json::Writer w;
        w.begin_object().field("t", "pong");
        const json::Value* ts = m.find("ts");
        if (ts && ts->type == json::Type::Number) w.key("ts").raw_number(ts->string);
        w.end_object();
        send_sealed(w.str());
    } else if (*type == "set") {
        if (auto command = proto::parse_set(m)) host_.command(*this, *command);
    }
    // Anything else is from a newer Mac app: ignored.
}

}  // namespace hl
