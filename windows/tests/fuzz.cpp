// Throws malformed, hostile and merely unlucky input at everything that reads bytes from the
// network: the frame decoder, the JSON reader, the message parsers and the connection state
// machine. It expects no particular answer, only that the rules hold whatever arrives:
//
//  - nothing crashes, and the decoder never buffers more than one frame;
//  - what the JSON reader accepts is what the writer would have written;
//  - a `set` that comes out of the parser is always within range;
//  - a session only ever starts for a paired Mac that sealed a frame with the session key,
//    and a command only ever reaches the app inside such a session;
//  - a Mac is only ever saved when the code typed on the PC is the one that Mac confirmed.
//
// Honest runs are mixed in and must succeed, so the harness can't pass by failing early.
//
//   fuzz.exe [rounds] [seed]
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <memory>
#include <string>
#include <vector>

#include "../src/core/bytes.h"
#include "../src/core/crypto.h"
#include "../src/core/frame.h"
#include "../src/core/json.h"
#include "../src/core/peer.h"
#include "../src/core/proto.h"

using namespace hl;

namespace {

uint64_t g_seed = 1, g_round = 0;
const char* g_stage = "";

[[noreturn]] void fail(int line, const char* what) {
    std::printf("\nFAILED in %s, round %llu of seed %llu, fuzz.cpp:%d: %s\n", g_stage,
                static_cast<unsigned long long>(g_round), static_cast<unsigned long long>(g_seed), line, what);
    std::exit(1);
}

#define REQUIRE(condition)                        \
    do {                                          \
        if (!(condition)) fail(__LINE__, #condition); \
    } while (0)

struct Rng {
    uint64_t state;
    uint64_t next() {  // splitmix64
        uint64_t z = (state += 0x9E3779B97F4A7C15ull);
        z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ull;
        z = (z ^ (z >> 27)) * 0x94D049BB133111EBull;
        return z ^ (z >> 31);
    }
    uint32_t below(uint32_t n) { return n ? static_cast<uint32_t>(next() % n) : 0; }
    bool one_in(uint32_t n) { return below(n) == 0; }
    Bytes bytes(size_t n) {
        Bytes out(n);
        for (auto& b : out) b = static_cast<uint8_t>(next());
        return out;
    }
};

// ---------------------------------------------------------------- mutations

const char* const kTokens[] = {"{",    "}",        "[",     "]",      ",",       ":",     "\"",   "\\",   "\\u0000",
                               "\\ud800", "null",  "true",  "false",  "1e999",   "-0",    "00",   "1.",   ".5",
                               "NaN",  "Infinity", "0x10",  "-",      "1e",      "\x80",  "\xff", "\xc0\xaf", "\xed\xa0\x80",
                               " ",    "\n",       "\t",    "\"t\":", "\"id\":", "\"volume\":", "99999999999999999999",
                               "-1e-400", "[[[[[[[[[[", "{\"a\":{\"a\":{\"a\":{\"a\":{\"a\":{\"a\":{\"a\":1}}}}}}}"};

std::string mutate(std::string s, Rng& r, const std::vector<std::string>& corpus) {
    int changes = 1 + static_cast<int>(r.below(4));
    for (int i = 0; i < changes; i++) {
        size_t at = s.empty() ? 0 : r.below(static_cast<uint32_t>(s.size()));
        switch (r.below(9)) {
        case 0:
            if (!s.empty()) s[at] = static_cast<char>(s[at] ^ (1 << r.below(8)));
            break;
        case 1:
            if (!s.empty()) s[at] = static_cast<char>(r.next());
            break;
        case 2:
            if (!s.empty()) s.erase(at, 1 + r.below(8));
            break;
        case 3:
            if (!s.empty()) s.insert(at, s.substr(at, 1 + r.below(16)));
            break;
        case 4: s.insert(at, kTokens[r.below(std::size(kTokens))]); break;
        case 5: s.resize(at); break;
        case 6: {
            const std::string& other = corpus[r.below(static_cast<uint32_t>(corpus.size()))];
            s = s.substr(0, at) + other.substr(other.empty() ? 0 : r.below(static_cast<uint32_t>(other.size())));
            break;
        }
        case 7: {
            Bytes junk = r.bytes(1 + r.below(6));
            s.insert(at, std::string(junk.begin(), junk.end()));
            break;
        }
        default:
            // Swap one token for another where a token starts.
            if (!s.empty()) s.replace(at, std::min<size_t>(s.size() - at, 1 + r.below(5)), kTokens[r.below(std::size(kTokens))]);
            break;
        }
    }
    return s;
}

std::vector<std::string> plain_corpus(const Bytes& mac_key, const Bytes& ephemeral) {
    return {
        R"({"t":"hello","v":1,"id":")" + base64_encode(mac_key) + R"(","e":")" + base64_encode(ephemeral) + R"("})",
        R"({"t":"pair-hello","v":1,"id":")" + base64_encode(mac_key) + R"(","name":"Peter's MacBook Pro"})",
        R"({"t":"pair-nonce","n":"AAECAwQFBgcICQoLDA0ODw=="})",
        R"({"t":"pair-confirm","m":"ikXRD8JfOvQ2zvy5g8V2okqr9fUr31sVwPk6xepbCUA="})",
        R"({"t":"pair-cancel","code":"cancelled"})",
        R"({"t":"error","code":"bad-request"})",
    };
}

const std::vector<std::string>& session_corpus() {
    static const std::vector<std::string> all = {
        R"({"t":"sub","stats":true,"procs":false,"audio":true,"levels":true})",
        R"({"t":"sub"})",
        R"({"t":"ping","ts":1733650000.25})",
        R"({"t":"set","target":"session","id":"s0123456789abcdef","volume":0.5,"muted":false})",
        R"({"t":"set","target":"device","id":"d0123456789abcdef","default":true})",
        R"({"t":"set","target":"device","id":"d0123456789abcdef","volume":1e3})",
        R"({"t":"set","target":"sonar","id":"chatRender","volume":-4,"muted":true})",
        R"({"t":"set","target":"chatmix","value":-0.25})",
        R"({"t":"set","target":"chatmix","value":77})",
        R"({"t":"later","anything":[1,2,{"b":null}],"s":"é😀\n","n":-1.5e3})",
    };
    return all;
}

// ---------------------------------------------------------------- 1. frames

void fuzz_frames(Rng& r) {
    const size_t limit = 1 + r.below(300);
    Bytes stream;
    std::vector<Bytes> expected;
    auto ending = FrameDecoder::Status::Ok;
    size_t left_over = 0;
    auto header = [&](uint32_t n) {
        for (int shift = 24; shift >= 0; shift -= 8) stream.push_back(static_cast<uint8_t>(n >> shift));
    };
    int parts = static_cast<int>(r.below(12));
    for (int i = 0; i < parts && ending == FrameDecoder::Status::Ok && left_over == 0; i++) {
        uint32_t kind = r.below(10);
        if (kind < 7) {
            Bytes payload = r.bytes(1 + r.below(static_cast<uint32_t>(limit)));
            FrameDecoder::encode_into(stream, payload);
            expected.push_back(std::move(payload));
        } else if (kind == 7) {
            header(0);
            ending = FrameDecoder::Status::Empty;
        } else if (kind == 8) {
            header(r.one_in(2) ? static_cast<uint32_t>(limit + 1 + r.below(1000)) : 0xFFFFFFFFu - r.below(1000));
            ending = FrameDecoder::Status::TooLarge;
        } else {
            // A frame that is cut short: the header promises more than follows.
            uint32_t promised = 1 + r.below(static_cast<uint32_t>(limit));
            header(promised);
            Bytes some = r.bytes(r.below(promised));
            append(stream, some);
            left_over = 4 + some.size();
        }
    }
    if (ending != FrameDecoder::Status::Ok) append(stream, r.bytes(r.below(64)));  // must be ignored
    if (ending == FrameDecoder::Status::Ok && left_over == 0 && r.one_in(3)) {
        size_t n = r.below(4);  // part of a header
        append(stream, Bytes(n, 0));
        left_over = n;
    }

    FrameDecoder decoder(limit);
    std::vector<Bytes> got;
    auto status = FrameDecoder::Status::Ok;
    for (size_t at = 0; at < stream.size();) {
        size_t n = std::min<size_t>(stream.size() - at, r.one_in(4) ? stream.size() : 1 + r.below(40));
        status = decoder.feed(ByteView(stream.data() + at, n), [&](ByteView frame) {
            got.emplace_back(frame.begin(), frame.end());
            return true;
        });
        at += n;
        REQUIRE(decoder.buffered() < 4 + limit);
    }
    REQUIRE(got == expected);
    REQUIRE(status == ending);
    if (ending == FrameDecoder::Status::Ok) {
        REQUIRE(decoder.buffered() == left_over);
    } else {
        // Once it has failed it stays failed, and holds on to nothing.
        REQUIRE(decoder.buffered() == 0);
        Bytes more = FrameDecoder::encode(r.bytes(1 + r.below(static_cast<uint32_t>(limit))));
        REQUIRE(decoder.feed(more, [&](ByteView) {
            fail(__LINE__, "a failed decoder gave out a frame");
            return true;
        }) == ending);
        REQUIRE(decoder.buffered() == 0);
    }
}

// ---------------------------------------------------------------- 2. JSON

struct Shape {
    size_t depth = 0, values = 0;
};

void inspect(const json::Value& v, size_t depth, Shape& shape) {
    shape.values++;
    switch (v.type) {
    case json::Type::Number: REQUIRE(std::isfinite(v.number)); break;
    case json::Type::String: REQUIRE(valid_utf8(v.string)); break;
    case json::Type::Array:
        shape.depth = std::max(shape.depth, depth + 1);
        for (const json::Value& item : v.items) inspect(item, depth + 1, shape);
        break;
    case json::Type::Object:
        shape.depth = std::max(shape.depth, depth + 1);
        for (size_t i = 0; i < v.members.size(); i++) {
            REQUIRE(valid_utf8(v.members[i].first));
            for (size_t j = 0; j < i; j++) REQUIRE(v.members[j].first != v.members[i].first);  // no duplicate keys
            inspect(v.members[i].second, depth + 1, shape);
        }
        break;
    default: break;
    }
}

void write(json::Writer& w, const json::Value& v) {
    switch (v.type) {
    case json::Type::Null: w.null(); break;
    case json::Type::Bool: w.value(v.boolean); break;
    case json::Type::Number: w.raw_number(v.string); break;
    case json::Type::String: w.value(v.string); break;
    case json::Type::Array:
        w.begin_array();
        for (const json::Value& item : v.items) write(w, item);
        w.end_array();
        break;
    case json::Type::Object:
        w.begin_object();
        for (const auto& [key, member] : v.members) {
            w.key(key);
            write(w, member);
        }
        w.end_object();
        break;
    }
}

bool same(const json::Value& a, const json::Value& b) {
    if (a.type != b.type) return false;
    switch (a.type) {
    case json::Type::Bool: return a.boolean == b.boolean;
    case json::Type::Number: return a.number == b.number;
    case json::Type::String: return a.string == b.string;
    case json::Type::Array:
        if (a.items.size() != b.items.size()) return false;
        for (size_t i = 0; i < a.items.size(); i++)
            if (!same(a.items[i], b.items[i])) return false;
        return true;
    case json::Type::Object:
        if (a.members.size() != b.members.size()) return false;
        for (size_t i = 0; i < a.members.size(); i++)
            if (a.members[i].first != b.members[i].first || !same(a.members[i].second, b.members[i].second)) return false;
        return true;
    default: return true;
    }
}

void check_set(const proto::SetCommand& c) {
    using Target = proto::SetCommand::Target;
    if (c.target == Target::ChatMix) {
        REQUIRE(c.value && *c.value >= -1 && *c.value <= 1);
        return;
    }
    REQUIRE(!c.id.empty() && c.id.size() <= 64);
    for (char ch : c.id) REQUIRE(std::isalnum(static_cast<unsigned char>(ch)) || ch == '-' || ch == '_' || ch == '.');
    if (c.volume) REQUIRE(*c.volume >= 0 && *c.volume <= 1);
    REQUIRE(c.volume || c.muted || c.make_default);
    REQUIRE(!c.make_default || c.target == Target::Device);
}

size_t g_json_accepted = 0, g_sets_parsed = 0;

void fuzz_json(Rng& r, const std::vector<std::string>& corpus) {
    std::string input;
    switch (r.below(8)) {
    case 0: {
        Bytes junk = r.bytes(r.below(200));
        input.assign(junk.begin(), junk.end());
        break;
    }
    case 1: input = corpus[r.below(static_cast<uint32_t>(corpus.size()))]; break;
    default: input = mutate(corpus[r.below(static_cast<uint32_t>(corpus.size()))], r, corpus); break;
    }
    json::Limits limits{1 + r.below(8), 1 + r.below(200)};
    json::Value value;
    bool ok = json::parse(input, value, limits);
    if (!valid_utf8(input)) REQUIRE(!ok);
    if (!ok) return;
    g_json_accepted++;

    REQUIRE(value.is_object());
    Shape shape;
    inspect(value, 0, shape);
    REQUIRE(shape.depth <= limits.max_depth);
    REQUIRE(shape.values <= limits.max_values);

    // What was read can be written, and reads back as the same thing.
    json::Writer w;
    write(w, value);
    json::Value again;
    REQUIRE(json::parse(w.str(), again, limits));
    REQUIRE(same(value, again));

    proto::parse_sub(value);
    if (auto command = proto::parse_set(value)) {
        g_sets_parsed++;
        check_set(*command);
    }
}

// ---------------------------------------------------------------- 3. text and encodings

size_t code_points(std::string_view s) {
    size_t n = 0;
    for (char c : s) n += (static_cast<unsigned char>(c) & 0xC0) != 0x80;
    return n;
}

void fuzz_text(Rng& r) {
    static const char* const pieces[] = {"A", " ", "Mac", "\xc3\xa9", "\xf0\x9f\x98\x80", "\x01", "\x7f", "\n", "\xc2\x85",
                                         "\xe2\x80\xa8", "\xe2\x80\xae", "\xff", "\xc0\x80", "\xed\xa0\x80", "\t", "'", "\""};
    std::string raw;
    if (r.one_in(4)) {
        Bytes junk = r.bytes(r.below(100));
        raw.assign(junk.begin(), junk.end());
    } else {
        int n = static_cast<int>(r.below(120));
        for (int i = 0; i < n; i++) raw += pieces[r.below(std::size(pieces))];
    }
    size_t most = 1 + r.below(80);
    std::string name = proto::clean_name(raw, "A Mac", most);
    REQUIRE(valid_utf8(name));
    REQUIRE(!name.empty() && name.front() != ' ' && name.back() != ' ');
    REQUIRE(name == "A Mac" || code_points(name) <= most);
    for (size_t i = 0; i < name.size(); i++) {
        unsigned char c = static_cast<unsigned char>(name[i]);
        REQUIRE(c >= 0x20 && c != 0x7F);
        if (c == 0xC2) REQUIRE(static_cast<unsigned char>(name[i + 1]) >= 0xA0);
    }

    // Base64 and hex only accept what they would have produced themselves.
    static const char alphabet[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=-_ \n";
    std::string encoded;
    if (r.one_in(2)) {
        encoded = base64_encode(r.bytes(r.below(90)));
        if (r.one_in(2) && !encoded.empty()) encoded[r.below(static_cast<uint32_t>(encoded.size()))] = alphabet[r.below(sizeof alphabet - 1)];
    } else {
        int n = static_cast<int>(r.below(100));
        for (int i = 0; i < n; i++) encoded += alphabet[r.below(sizeof alphabet - 1)];
    }
    size_t max_len = r.below(80);
    Bytes decoded;
    if (base64_decode(encoded, decoded, max_len)) {
        REQUIRE(decoded.size() <= max_len);
        REQUIRE(base64_encode(decoded) == encoded);
    }
    Bytes from;
    std::string hex = to_hex(r.bytes(r.below(40)));
    if (r.one_in(2) && !hex.empty()) hex[r.below(static_cast<uint32_t>(hex.size()))] = static_cast<char>(r.next());
    if (r.one_in(5)) hex += 'a';
    if (from_hex(hex, from)) {
        std::string lower = hex;
        for (char& c : lower) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
        REQUIRE(to_hex(from) == lower);
    }
}

// ---------------------------------------------------------------- 4. a connection

/// Keys are made once: making them is by far the slowest thing here.
struct World {
    crypto::PrivateKey pc;
    std::vector<crypto::PrivateKey> macs;        // the first two are paired, the third is a stranger
    std::vector<crypto::PrivateKey> ephemerals;
    std::string info = R"({"t":"info","host":"FUZZ-PC","cores":16})";

    World() {
        auto make = [] {
            auto key = crypto::PrivateKey::generate();
            if (!key) fail(__LINE__, "no key could be made");
            return std::move(*key);
        };
        pc = make();
        for (int i = 0; i < 3; i++) macs.push_back(make());
        for (int i = 0; i < 4; i++) ephemerals.push_back(make());
    }
};

struct Host : PeerHost {
    World& world;
    std::vector<Bytes> paired;
    proto::PairingGate gate;
    uint64_t now = 0;
    Peer* ready = nullptr;
    int accepted = 0, ended = 0, sessions = 0, commands = 0, sub_changes = 0, newly_paired = 0;

    explicit Host(World& w) : world(w) {}

    const crypto::PrivateKey& identity() override { return world.pc; }
    std::string pc_name() override { return "FUZZ-PC"; }
    std::string info_message() override { return world.info; }
    bool is_paired(ByteView key) override {
        for (const Bytes& p : paired)
            if (ct_equal(p, key)) return true;
        return false;
    }
    proto::PairingGate::Answer pairing_request(Peer& peer) override {
        auto answer = gate.request(&peer, now);
        if (answer == proto::PairingGate::Answer::Accept) accepted++;
        return answer;
    }
    void pairing_ready(Peer& peer) override {
        REQUIRE(gate.holder() == &peer);
        ready = &peer;
    }
    void pairing_ended(Peer& peer, PairEnd how) override {
        REQUIRE(gate.holder() == &peer);
        gate.release(&peer);
        ended++;
        if (ready == &peer) ready = nullptr;
        if (how != PairEnd::Paired) return;
        REQUIRE(crypto::valid_public_key(peer.mac_key()));
        REQUIRE(valid_utf8(peer.mac_name()) && code_points(peer.mac_name()) <= 64);
        paired.push_back(peer.mac_key());
        newly_paired++;
    }
    void session_started(Peer& peer) override {
        REQUIRE(is_paired(peer.mac_key()));
        sessions++;
    }
    void subscriptions_changed(Peer& peer) override {
        REQUIRE(peer.in_session());
        sub_changes++;
    }
    void command(Peer& peer, const proto::SetCommand& c) override {
        REQUIRE(peer.in_session());
        check_set(c);
        commands++;
    }
};

size_t g_sessions = 0, g_pairings = 0, g_commands = 0, g_turned_away = 0;

struct Run {
    World& world;
    Rng& r;
    Host host;
    uint64_t now = 1000;
    std::unique_ptr<Peer> peer;
    FrameDecoder from_pc{2 * 1024 * 1024};
    std::deque<Bytes> frames;  // from the PC, not yet looked at

    // The Mac this run plays.
    size_t who = 0, ephemeral = 0;
    crypto::Aead seal, open;
    uint64_t sent = 0, received = 0;
    int sealed_seen = 0;      // frames from the PC that were not plain JSON
    bool keys_good = false;   // the PC's first sealed frame opened and was its info
    bool proved = false;      // a correctly sealed frame went to the PC
    int sealed_right = 0;     // frames sealed with the right key and counter
    Bytes last_sealed;

    Run(World& w, Rng& rng) : world(w), r(rng), host(w) {
        host.paired = {world.macs[0].public_key(), world.macs[1].public_key()};
        host.now = now;
        if (r.one_in(2)) host.gate.open(now);
        peer = std::make_unique<Peer>(host, now);
    }

    void rules() {
        Peer& p = *peer;
        REQUIRE(!p.in_session() || proved);
        REQUIRE(host.sessions <= (proved ? 1 : 0));
        REQUIRE(host.commands <= sealed_right);
        REQUIRE(host.sub_changes <= sealed_right);
        REQUIRE(host.ended <= host.accepted);
        REQUIRE(host.accepted <= 1);
        if (p.closed()) {
            REQUIRE(host.ended == host.accepted);
            REQUIRE(host.gate.holder() != &p);
            REQUIRE(!p.pairing());
        }
        REQUIRE(p.pairing() == (host.gate.holder() == &p));
    }

    /// Takes what the PC queued. Before the session every frame is small, readable JSON;
    /// once this Mac holds the keys, every later frame opens with the next counter.
    void drain() {
        auto status = from_pc.feed(peer->outbox(), [&](ByteView f) {
            frames.emplace_back(f.begin(), f.end());
            return true;
        });
        REQUIRE(status == FrameDecoder::Status::Ok);
        peer->outbox().clear();
    }

    void deliver(ByteView bytes) {
        for (size_t at = 0; at < bytes.size();) {
            size_t n = std::min<size_t>(bytes.size() - at, r.one_in(3) ? bytes.size() : 1 + r.below(60));
            now += r.below(20);
            host.now = now;
            peer->receive(ByteView(bytes.data() + at, n), now);
            at += n;
            rules();
        }
        drain();
    }
    void say(std::string_view json) { deliver(FrameDecoder::encode(view(json))); }

    json::Value next_plain() {
        json::Value message;
        if (frames.empty()) return message;
        Bytes frame = std::move(frames.front());
        frames.pop_front();
        REQUIRE(frame.size() <= 8 * 1024);
        REQUIRE(json::parse(text(frame), message));
        return message;
    }

    static std::string type(const json::Value& m) {
        const std::string* t = m.string_at("t");
        return t ? *t : "";
    }
    static Bytes b64(const json::Value& m, const char* key) {
        Bytes out;
        const std::string* s = m.string_at(key);
        if (s) base64_decode(*s, out, 4096);
        return out;
    }

    void check_closed_for_good() {
        // Whatever arrives after the end changes nothing.
        int sessions = host.sessions, commands = host.commands, ended = host.ended;
        size_t known = host.paired.size();
        deliver(FrameDecoder::encode(r.bytes(1 + r.below(100))));
        say(session_corpus()[r.below(static_cast<uint32_t>(session_corpus().size()))]);
        peer->tick(now + 1'000'000);
        REQUIRE(peer->closed() && peer->outbox().empty() && frames.empty());
        REQUIRE(!peer->send(world.info));
        REQUIRE(peer->submit_pairing_code("123456123456", now) == Peer::CodeResult::NotWaiting);
        REQUIRE(sessions == host.sessions && commands == host.commands && ended == host.ended && known == host.paired.size());
    }

    // -------------------------------------------------------- a session attempt

    void session(bool honest) {
        who = honest ? r.below(2) : r.below(3);
        ephemeral = r.below(static_cast<uint32_t>(world.ephemerals.size()));
        const crypto::PrivateKey& identity = world.macs[who];
        const crypto::PrivateKey& eph = world.ephemerals[ephemeral];
        auto corpus = plain_corpus(identity.public_key(), eph.public_key());
        bool intact = honest || !r.one_in(3);
        say(intact ? corpus[0] : mutate(corpus[0], r, corpus));

        json::Value hello = next_plain();
        if (type(hello) != "hello") {
            // Turned away. A stranger hears why; nobody gets any further.
            if (intact) {
                REQUIRE(who == 2 && type(hello) == "error" && *hello.string_at("code") == "unknown-device");
                g_turned_away++;
            }
            REQUIRE(peer->closed());
            return;
        }
        REQUIRE(peer->state() == Peer::State::AwaitFirstSealed);
        REQUIRE(frames.size() == 1);  // the sealed info, and nothing else until this Mac proves itself
        Bytes pc_static = b64(hello, "id"), pc_ephemeral = b64(hello, "e");
        REQUIRE(ct_equal(pc_static, world.pc.public_key()));
        auto ee = eph.shared_secret(pc_ephemeral), es = eph.shared_secret(pc_static), se = identity.shared_secret(pc_ephemeral);
        REQUIRE(ee && es && se);
        proto::SessionKeys keys = proto::session_keys(*ee, *es, *se, identity.public_key(), eph.public_key(), pc_static, pc_ephemeral);
        seal = crypto::Aead(keys.mac_to_pc);
        open = crypto::Aead(keys.pc_to_mac);
        Bytes plain;
        keys_good = open.open(0, frames.front(), plain) && text(plain) == world.info;
        frames.pop_front();
        received = 1;
        if (intact) REQUIRE(keys_good);

        int steps = honest ? 6 : 1 + static_cast<int>(r.below(10));
        for (int i = 0; i < steps && !peer->closed(); i++) {
            const auto& messages = session_corpus();
            std::string message = messages[r.below(static_cast<uint32_t>(messages.size()))];
            uint32_t kind = honest ? 0 : r.below(12);
            if (kind <= 4 || (kind >= 9 && last_sealed.empty())) {
                // A properly sealed frame, sometimes with nonsense inside.
                if (kind >= 3 && !honest) message = mutate(message, r, messages);
                if (kind == 4) {
                    Bytes junk = r.bytes(r.below(64));
                    message.assign(junk.begin(), junk.end());
                }
                last_sealed = seal.seal(sent++, view(message));
                if (keys_good) {
                    proved = true;
                    sealed_right++;
                }
                deliver(FrameDecoder::encode(last_sealed));
                if (honest) REQUIRE(peer->in_session());
            } else if (kind == 5) {
                deliver(FrameDecoder::encode(seal.seal(sent + 1 + r.below(5), view(message))));  // a skipped counter
                REQUIRE(peer->closed());
            } else if (kind == 6) {
                Bytes sealed = seal.seal(sent, view(message));
                sealed[r.below(static_cast<uint32_t>(sealed.size()))] ^= static_cast<uint8_t>(1 << r.below(8));
                deliver(FrameDecoder::encode(sealed));
                REQUIRE(peer->closed());
            } else if (kind == 7) {
                say(message);  // not sealed at all
                REQUIRE(peer->closed());
            } else if (kind == 8) {
                now += r.one_in(2) ? r.below(40'000) : r.below(2'000);
                host.now = now;
                peer->tick(now);
                rules();
                drain();
            } else if (kind == 9) {
                deliver(FrameDecoder::encode(last_sealed));  // the same frame again
                REQUIRE(peer->closed());
            } else if (kind == 10) {
                Bytes cut(last_sealed.begin(), last_sealed.begin() + static_cast<ptrdiff_t>(r.below(static_cast<uint32_t>(last_sealed.size()))));
                if (!cut.empty()) deliver(FrameDecoder::encode(cut));
                if (!cut.empty()) REQUIRE(peer->closed());
            } else {
                // The app has something for this Mac.
                bool took = peer->send(R"({"t":"stats","cpu":0.5})");
                REQUIRE(took == peer->in_session());
                drain();
            }
            // Everything the PC sends in a session opens in order with the session key.
            while (keys_good && !frames.empty()) {
                REQUIRE(open.open(received++, frames.front(), plain));
                json::Value out;
                REQUIRE(json::parse(text(plain), out, {8, 4096}));
                frames.pop_front();
            }
            frames.clear();
        }
        if (honest) {
            REQUIRE(peer->in_session() && host.sessions == 1);
            g_sessions++;
        }
        g_commands += static_cast<size_t>(host.commands);
    }

    // -------------------------------------------------------- a pairing attempt

    void pairing(bool honest) {
        if (honest && !host.gate.is_open(now)) host.gate.open(now);
        who = 2;
        const crypto::PrivateKey& identity = world.macs[who];
        auto corpus = plain_corpus(identity.public_key(), world.ephemerals[0].public_key());
        bool intact = honest || !r.one_in(4);
        bool window_open = host.gate.is_open(now);
        say(intact ? corpus[1] : mutate(corpus[1], r, corpus));
        json::Value commit = next_plain();
        if (type(commit) != "pair-commit") {
            if (intact) REQUIRE(!window_open && type(commit) == "error" && *commit.string_at("code") == "not-pairing");
            REQUIRE(peer->closed() && host.accepted == 0);  // turned away before it took the pairing slot
            return;
        }
        REQUIRE(window_open && host.accepted == 1 && host.ready == nullptr);
        Bytes pc_key = b64(commit, "id"), commitment = b64(commit, "c");
        REQUIRE(ct_equal(pc_key, world.pc.public_key()));

        Bytes mac_nonce = r.bytes(proto::kNonceSize);
        std::string nonce = R"({"t":"pair-nonce","n":")" + base64_encode(mac_nonce) + R"("})";
        bool nonce_intact = honest || !r.one_in(4);
        say(nonce_intact ? nonce : mutate(nonce, r, corpus));
        json::Value reveal = next_plain();
        if (type(reveal) != "pair-nonce") {
            REQUIRE(!nonce_intact && peer->closed());
            return;
        }
        REQUIRE(host.ready == peer.get() && peer->state() == Peer::State::PairAwaitCode);
        Bytes pc_nonce = b64(reveal, "n");
        // What a Mac checks: the PC chose its nonce before it saw ours.
        REQUIRE(ct_equal(proto::pair_commitment(pc_nonce, pc_key, peer->mac_key()), commitment));
        crypto::Key32 transcript = proto::pair_transcript(peer->mac_key(), pc_key, mac_nonce, pc_nonce);
        std::string check = proto::pair_check(transcript);
        char digits[8];
        std::snprintf(digits, sizeof digits, "%06u", r.below(1'000'000));
        std::string secret = digits;

        std::string typed_secret;    // the last six digits the PC took
        std::string confirm_secret;  // the secret this Mac's confirmation was made with
        int steps = honest ? 2 : 1 + static_cast<int>(r.below(6));
        for (int i = 0; i < steps && !peer->closed(); i++) {
            uint32_t kind = honest ? static_cast<uint32_t>(i) : r.below(10);
            if (kind == 0 || kind == 2 || kind == 3) {
                // Someone types a code: the right one, a wrong second half, or anything at all.
                std::string code = check + secret;
                if (kind == 2) code = check + (secret == "000000" ? "000001" : "000000");
                if (kind == 3) {
                    code = mutate(code, r, corpus);
                }
                auto result = peer->submit_pairing_code(code, now);
                if (result == Peer::CodeResult::Accepted) typed_secret = code.substr(6);
                if (kind == 0 && peer->state() != Peer::State::Closed && typed_secret.empty()) REQUIRE(nonce_intact == false);
                rules();
                drain();
            } else if (kind == 1 || kind == 4) {
                // The Mac confirms: honestly, or with a secret of its own choosing.
                std::string with = kind == 1 ? secret : "999999";
                json::Writer w;
                w.begin_object().field("t", "pair-confirm").field("m", base64_encode(proto::pair_confirm(transcript, proto::Side::Mac, with))).end_object();
                confirm_secret = with;
                say(w.str());
            } else if (kind == 5) {
                say(mutate(corpus[3], r, corpus));
            } else if (kind == 6) {
                say(corpus[4]);  // the Mac cancels
                REQUIRE(peer->closed());
            } else if (kind == 7) {
                now += r.one_in(2) ? r.below(200'000) : r.below(5'000);
                host.now = now;
                peer->tick(now);
                rules();
                drain();
            } else if (kind == 8) {
                if (r.one_in(2)) peer->cancel_pairing();
                else peer->connection_lost();
                rules();
                REQUIRE(peer->closed());
            } else {
                say(mutate(corpus[r.below(static_cast<uint32_t>(corpus.size()))], r, corpus));
            }
            // A Mac is saved only when the code typed is the one it confirmed.
            if (host.newly_paired) {
                REQUIRE(host.newly_paired == 1 && !typed_secret.empty() && typed_secret == confirm_secret);
                REQUIRE(ct_equal(host.paired.back(), peer->mac_key()));
            }
            // The PC's own proof only ever speaks for the digits that were typed.
            while (!frames.empty()) {
                json::Value out = next_plain();
                if (type(out) != "pair-confirm") continue;
                REQUIRE(!typed_secret.empty());
                REQUIRE(ct_equal(b64(out, "m"), proto::pair_confirm(transcript, proto::Side::PC, typed_secret)));
            }
        }
        if (honest) {
            REQUIRE(host.newly_paired == 1 && peer->closed());
            g_pairings++;
        }
    }

    // -------------------------------------------------------- anything at all

    void noise() {
        auto corpus = plain_corpus(world.macs[r.below(3)].public_key(), world.ephemerals[0].public_key());
        int steps = 1 + static_cast<int>(r.below(8));
        for (int i = 0; i < steps && !peer->closed(); i++) {
            switch (r.below(6)) {
            case 0: deliver(r.bytes(r.below(300))); break;
            case 1: deliver(FrameDecoder::encode(r.bytes(1 + r.below(200)))); break;
            case 2: say(mutate(corpus[r.below(static_cast<uint32_t>(corpus.size()))], r, corpus)); break;
            case 3: say(mutate(session_corpus()[r.below(static_cast<uint32_t>(session_corpus().size()))], r, corpus)); break;
            case 4:
                now += r.below(8'000);
                host.now = now;
                peer->tick(now);
                rules();
                drain();
                break;
            default: {
                Bytes header = {0, static_cast<uint8_t>(r.below(2)), static_cast<uint8_t>(r.next()), static_cast<uint8_t>(r.next())};
                deliver(header);
                break;
            }
            }
            // Nothing here holds a key, so nothing here may get anywhere.
            REQUIRE(!peer->in_session() && host.sessions == 0 && host.commands == 0 && host.newly_paired == 0);
            while (!frames.empty()) {
                Bytes frame = std::move(frames.front());
                frames.pop_front();
                json::Value out;
                if (json::parse(text(frame), out)) continue;
                // A hello that came through the mangling in one piece is answered with the
                // sealed info, and with nothing after it.
                REQUIRE(peer->state() == Peer::State::AwaitFirstSealed || peer->closed());
                REQUIRE(++sealed_seen == 1);
            }
        }
    }
};

void fuzz_peer(Rng& r, World& world) {
    Run run(world, r);
    switch (r.below(10)) {
    case 0: run.session(true); break;
    case 1: run.pairing(true); break;
    case 2:
    case 3:
    case 4: run.session(false); break;
    case 5:
    case 6:
    case 7: run.pairing(false); break;
    default: run.noise(); break;
    }
    run.rules();
    if (run.peer->closed() || r.one_in(2)) {
        if (!run.peer->closed()) {
            run.peer->connection_lost();
            run.rules();
        }
        run.drain();  // a goodbye that was still queued
        run.frames.clear();
        run.check_closed_for_good();
    }
}

}  // namespace

int main(int argc, char** argv) {
    uint64_t rounds = argc > 1 ? std::strtoull(argv[1], nullptr, 10) : 20000;
    g_seed = argc > 2 ? std::strtoull(argv[2], nullptr, 10) : 1;
    Rng r{g_seed * 0x2545F4914F6CDD1Dull + 1};
    World world;
    auto corpus = plain_corpus(world.macs[0].public_key(), world.ephemerals[0].public_key());
    corpus.insert(corpus.end(), session_corpus().begin(), session_corpus().end());

    // The connection rounds do real key agreement, so there are fewer of them.
    uint64_t connections = rounds / 4;
    for (g_round = 0, g_stage = "frames"; g_round < rounds; g_round++) fuzz_frames(r);
    for (g_round = 0, g_stage = "json"; g_round < rounds; g_round++) fuzz_json(r, corpus);
    for (g_round = 0, g_stage = "text"; g_round < rounds; g_round++) fuzz_text(r);
    for (g_round = 0, g_stage = "connection"; g_round < connections; g_round++) fuzz_peer(r, world);

    std::printf("fuzz: %llu rounds of frames, JSON and text, %llu connections, seed %llu: no rule broken\n",
                static_cast<unsigned long long>(rounds), static_cast<unsigned long long>(connections),
                static_cast<unsigned long long>(g_seed));
    std::printf("      %zu documents read, %zu commands parsed; %zu honest sessions, %zu honest pairings, %zu strangers turned away, %zu commands run\n",
                g_json_accepted, g_sets_parsed, g_sessions, g_pairings, g_turned_away, g_commands);
    if (rounds >= 2000 && (!g_json_accepted || !g_sets_parsed || !g_sessions || !g_pairings || !g_turned_away || !g_commands)) {
        std::printf("FAILED: some of the honest paths were never reached\n");
        return 1;
    }
    return 0;
}
