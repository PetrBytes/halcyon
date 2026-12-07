// Tests for the protocol core. The vectors are the ones in docs/PC_LINK.md, which the
// Mac app's tests (Tests/HalcyonLinkTests) pin as well.
#include <cmath>
#include <cstdlib>
#include <deque>
#include <memory>

#include "../src/core/bytes.h"
#include "../src/core/crypto.h"
#include "../src/core/frame.h"
#include "../src/core/json.h"
#include "../src/core/peer.h"
#include "../src/core/proto.h"
#include "test.h"

using namespace hl;

namespace v {
const char* mac_static_priv = "b24ce8dc08d469385b0dcd19793eda537f1e736f26826162ede66c3144440e2c";
const char* mac_ephemeral_priv = "d72b91157c47ee8a30186c05ac1c6e085b22e7de37f6c305ce19ccdafb4ef899";
const char* pc_static_priv = "7b451b074832b76b20a869d485ab372119ff49cefa81dc965c4b0dad77dc879f";
const char* pc_ephemeral_priv = "eba56b639d55dbe53539751bbfe4b4acede93ef863cd57c6f466f4ffeb6aafe3";
const char* mac_static_pub =
    "0484b4d31ece7077e07e4395898d90473a6784d4a237134dd386f1a88a1a0b5a9a61a2e86d9d493906a1e53d47d7e426f44fb406deb779ca2103a1f9bb68bd35d1";
const char* mac_ephemeral_pub =
    "043ae07941d40369e74b76517ec76d46817713f7a5e3f76bf063b2ab3cfce9260299e793d419234956c65d9adf59b35c02f90ba21cd1b11af47d965f0f65130b25";
const char* pc_static_pub =
    "042eb2256ad4f9d6e90c734346953efd30ac3488367a8a3a0581a0000194399aba1519def2994bbb2f31b8be4422753c1f8c1dbb01a98c201ae1b4e395a431bc5a";
const char* pc_ephemeral_pub =
    "04baaa4e1148fc39456e51b7289f1efef796bbab55eb1da197024d641045076f6e62c90a6553947957bdc896500263074f371b7cf626e8ba0a64f0c225d9439bc1";
const char* ee = "70e32facf7d2e07c49c2a3ffe2168fd66b9117ee7830493838bb59390db53b28";
const char* es = "d20f995de5a59ad88f29b0c3f1fb3184009d4fbf85611edc962e2fb345f1fcb8";
const char* se = "b2ffccc9c313b4ba175a6f5b022934ef4cde6f5772942dd4a48c4cb4210d3cc1";
const char* key_mac_to_pc = "6e0ff8ffa694ad2d86c83ba3bc9a7397db191f028094befb19c113c5405da3ce";
const char* key_pc_to_mac = "947a920044e76e86a21d8f999c9a122792509fb44ef7d0b5d996841a69a29bb1";
const char* plaintext_mac_to_pc = R"({"t":"sub","stats":true})";
const char* sealed_mac_to_pc_counter0 =
    "5de8616baea687513ee704c3e4d33ea34f9f8c71bbdf9f0b038d6de5b9be7b61fdf24f758eef2a02";
const char* sealed_mac_to_pc_counter1 =
    "ad993a0156da16348847fd38fbb673d5a82b39ec67a319d71bf9a9d991f4b77454a88ec3c18d7483";
const char* plaintext_pc_to_mac = R"({"t":"info","host":"PC"})";
const char* sealed_pc_to_mac_counter0 =
    "c69c2eaf86c00b75dd842633293df3b2bd682774143a7451d6b8e82ef08b5533c7b5c1f114eb4aad";
const char* pair_mac_nonce = "000102030405060708090a0b0c0d0e0f";
const char* pair_pc_nonce = "101112131415161718191a1b1c1d1e1f";
const char* pair_commitment = "1758ef7b2c23e65e3ecbed32d01e4fecf5285409ca318d2dca671c0da2afadf1";
const char* pair_transcript = "cc9ded4df461183bb7712ce8ed9122c024a35a7e4d1c34cad7f8b6352a4887d0";
const char* pair_check = "901965";
const char* pair_secret = "357716";
const char* pair_confirm_pc = "720f75bd116f5060daeb46f98c43e17b30c31b86dcee9a2aaf4174f72072c01f";
const char* pair_confirm_mac = "8a45d10fc25f3af436cefcb983c576a24aabf5f52bdf5b15c0f93ac5ea5b0940";
const char* pc_fingerprint = "9eb747f6";
const char* mac_fingerprint = "c2159f05";
}  // namespace v

static Bytes hex(std::string_view s) {
    Bytes b;
    if (!from_hex(s, b)) {
        std::printf("bad hex literal in a test\n");
        std::abort();
    }
    return b;
}

template <typename T>
static std::string hexs(const T& bytes) {
    return to_hex(ByteView(bytes));
}

static crypto::Key32 key32(std::string_view s) {
    Bytes b = hex(s);
    crypto::Key32 k{};
    std::copy(b.begin(), b.end(), k.begin());
    return k;
}

static Bytes framed(std::string_view json) { return FrameDecoder::encode(view(json)); }

// MARK: bytes

TEST(hex_round_trip) {
    Bytes b;
    CHECK(from_hex("00ff7A", b));
    CHECK_EQ(to_hex(b), "00ff7a");
    CHECK(!from_hex("0", b));
    CHECK(!from_hex("zz", b));
    CHECK(from_hex("", b) && b.empty());
}

TEST(base64_matches_rfc4648) {
    const char* plain[] = {"", "f", "fo", "foo", "foob", "fooba", "foobar"};
    const char* coded[] = {"", "Zg==", "Zm8=", "Zm9v", "Zm9vYg==", "Zm9vYmE=", "Zm9vYmFy"};
    for (int i = 0; i < 7; i++) {
        CHECK_EQ(base64_encode(view(plain[i])), coded[i]);
        Bytes out;
        CHECK(base64_decode(coded[i], out, 100));
        CHECK_EQ(std::string(text(out)), plain[i]);
    }
}

TEST(base64_is_strict) {
    Bytes out;
    CHECK(!base64_decode("Zg=", out, 100));      // length not a multiple of 4
    CHECK(!base64_decode("Zg", out, 100));       // missing padding
    CHECK(!base64_decode("Zh==", out, 100));     // stray bits after the data
    CHECK(!base64_decode("Zm9=", out, 100) || to_hex(out) == "666f");  // "Zm8=" is the only spelling
    CHECK(!base64_decode("Zm9=", out, 100));
    CHECK(!base64_decode("Zg==\n", out, 100));
    CHECK(!base64_decode("Z g=", out, 100));
    CHECK(!base64_decode("Zg=a", out, 100));
    CHECK(!base64_decode("====", out, 100));
    CHECK(!base64_decode("Z===", out, 100));
    CHECK(!base64_decode("Zm9v====", out, 100));
    CHECK(!base64_decode("Zm9-", out, 100));     // url-safe alphabet is not accepted
    CHECK(!base64_decode("Zm9vYmFy", out, 5));   // over the caller's limit
    CHECK(base64_decode("Zm9vYmFy", out, 6));
}

TEST(constant_time_compare) {
    Bytes a = {1, 2, 3}, b = {1, 2, 3}, c = {1, 2, 4}, d = {1, 2};
    CHECK(ct_equal(a, b));
    CHECK(!ct_equal(a, c));
    CHECK(!ct_equal(a, d));
    CHECK(ct_equal(Bytes{}, Bytes{}));
}

TEST(utf8_validation) {
    CHECK(valid_utf8("plain"));
    CHECK(valid_utf8("caf\xC3\xA9 \xE2\x82\xAC \xF0\x9F\x8E\xA7"));
    CHECK(!valid_utf8("\xC3"));                 // truncated
    CHECK(!valid_utf8("\xC0\xAF"));             // overlong
    CHECK(!valid_utf8("\xE0\x80\xAF"));         // overlong
    CHECK(!valid_utf8("\xED\xA0\x80"));         // surrogate
    CHECK(!valid_utf8("\xF4\x90\x80\x80"));     // past U+10FFFF
    CHECK(!valid_utf8("\x80"));                 // stray continuation
    CHECK(!valid_utf8("\xFF"));
}

// MARK: json

static bool parses(std::string_view s) {
    json::Value v;
    return json::parse(s, v);
}

TEST(json_reads_what_the_mac_sends) {
    json::Value m;
    CHECK(json::parse(R"({"t":"sub","stats":true,"procs":false,"audio":true,"levels":false})", m));
    CHECK_EQ(*m.string_at("t"), "sub");
    CHECK_EQ(*m.bool_at("stats"), true);
    CHECK_EQ(*m.bool_at("procs"), false);
    CHECK(m.find("missing") == nullptr);
    CHECK(!m.bool_at("t"));   // wrong type reads as absent
    CHECK(!m.string_at("stats"));

    CHECK(json::parse(" {\"t\" : \"set\" , \"volume\":0.5,\"n\":-12,\"e\":1.5E-3,\"z\":-0,\"big\":1e5,\"a\":[1,[2,3],{}],\"o\":{\"x\":null}} \n", m));
    CHECK_EQ(*m.number_at("volume"), 0.5);
    CHECK_EQ(*m.number_at("n"), -12.0);
    CHECK_EQ(*m.number_at("e"), 0.0015);
    CHECK_EQ(*m.number_at("big"), 100000.0);
    CHECK_EQ(m.find("e")->string, "1.5E-3");   // the original token is kept
    CHECK_EQ(m.find("a")->items.size(), size_t(3));
    CHECK(m.find("o")->find("x")->type == json::Type::Null);
}

TEST(json_strings_and_escapes) {
    json::Value m;
    CHECK(json::parse(R"({"s":"a\"b\\c\/d\n\t\u0041\u00e9\ud83c\udfa7"})", m));
    CHECK_EQ(*m.string_at("s"), "a\"b\\c/d\n\tA\xC3\xA9\xF0\x9F\x8E\xA7");
    CHECK(json::parse("{\"s\":\"caf\xC3\xA9\"}", m));
    CHECK(!parses(R"({"s":"\ud83c"})"));          // lone high surrogate
    CHECK(!parses(R"({"s":"\udfa7"})"));          // lone low surrogate
    CHECK(!parses(R"({"s":"\ud83c\u0041"})"));    // high surrogate followed by something else
    CHECK(!parses(R"({"s":"\x41"})"));            // unknown escape
    CHECK(!parses(R"({"s":"\u12"})"));
    CHECK(!parses("{\"s\":\"a\nb\"}"));           // raw control character
    CHECK(!parses("{\"s\":\"\xC3\"}"));           // invalid UTF-8
    CHECK(!parses("{\"s\":\"\xC0\xAF\"}"));
    CHECK(!parses(R"({"s":"unterminated)"));
}

TEST(json_rejects_everything_else) {
    const char* bad[] = {
        "", " ", "null", "[]", "\"x\"", "1", "{", "}", "{\"a\"}", "{\"a\":}", "{\"a\":1,}", "{,}", "{\"a\":1 \"b\":2}",
        "{\"a\":1}x", "{\"a\":1}{}", "{'a':1}", "{a:1}", "{\"a\":01}", "{\"a\":+1}", "{\"a\":.5}", "{\"a\":1.}",
        "{\"a\":1e}", "{\"a\":1e+}", "{\"a\":-}", "{\"a\":NaN}", "{\"a\":Infinity}", "{\"a\":1e999}", "{\"a\":tru}",
        "{\"a\":True}", "{\"a\":[1,]}", "{\"a\":[1 2]}", "{\"a\":[}", "{\"a\":1,\"a\":2}", "{\"a\":1}//c",
        "{\"a\":/*c*/1}", "\xEF\xBB\xBF{}",
    };
    for (const char* s : bad) {
        if (parses(s)) test::fail(__FILE__, __LINE__, std::string("accepted: ") + s);
    }
    CHECK(parses("{}"));
    CHECK(parses("{\"a\":[]}"));
}

TEST(json_limits_depth_and_size) {
    json::Value m;
    std::string deep = "{\"a\":";
    for (int i = 0; i < 9; i++) deep += "[";
    for (int i = 0; i < 9; i++) deep += "]";
    deep += "}";
    CHECK(!json::parse(deep, m));                       // default depth is 8
    CHECK(json::parse(deep, m, json::Limits{16, 512}));
    std::string very_deep(100000, '[');
    CHECK(!json::parse("{\"a\":" + very_deep, m));      // and no stack to blow

    std::string wide = "{\"a\":[";
    for (int i = 0; i < 600; i++) wide += i ? ",1" : "1";
    wide += "]}";
    CHECK(!json::parse(wide, m));                       // default is 512 values
    CHECK(json::parse(wide, m, json::Limits{8, 1000}));
    CHECK(!json::parse("{\"n\":" + std::string(80, '1') + "}", m));   // absurdly long number
}

TEST(json_writer_output_is_valid) {
    json::Writer w;
    w.begin_object()
        .field("t", "audio")
        .field("name", std::string("Quote\" Back\\ Tab\t Bell\x07 Caf\xC3\xA9 Bad\xFF"))
        .field("on", true)
        .field("n", uint64_t(18446744073709551615ull))
        .field("i", -5)
        .field("d", 0.25)
        .field("whole", 3.0);
    w.key("nan").value(std::nan(""));
    w.key("list").begin_array().value(1).value("two").begin_object().field("x", false).end_object().end_array();
    w.key("empty").begin_array().end_array();
    w.key("ts").raw_number("1796637890.123456");
    w.end_object();
    std::string out = w.take();
    CHECK_EQ(out, "{\"t\":\"audio\",\"name\":\"Quote\\\" Back\\\\ Tab\\t Bell\\u0007 Caf\xC3\xA9 Bad\xEF\xBF\xBD\",\"on\":true,"
                  "\"n\":18446744073709551615,\"i\":-5,\"d\":0.25,\"whole\":3,\"nan\":null,"
                  "\"list\":[1,\"two\",{\"x\":false}],\"empty\":[],\"ts\":1796637890.123456}");
    json::Value m;
    CHECK(json::parse(out, m, json::Limits{8, 512}));
    CHECK_EQ(*m.string_at("name"), "Quote\" Back\\ Tab\t Bell\x07 Caf\xC3\xA9 Bad\xEF\xBF\xBD");
}

// MARK: frames

TEST(frames_split_across_reads) {
    FrameDecoder d(1024);
    Bytes stream = framed("hello");
    append(stream, framed("world!"));
    std::vector<std::string> got;
    for (uint8_t byte : stream) {
        CHECK(d.feed(ByteView(&byte, 1), [&](ByteView f) {
            got.emplace_back(text(f));
            return true;
        }) == FrameDecoder::Status::Ok);
    }
    CHECK_EQ(got.size(), size_t(2));
    CHECK_EQ(got[0], "hello");
    CHECK_EQ(got[1], "world!");
    CHECK_EQ(d.buffered(), size_t(0));
}

TEST(frames_many_in_one_read) {
    FrameDecoder d(1024);
    Bytes stream;
    for (int i = 0; i < 50; i++) append(stream, framed("frame " + std::to_string(i)));
    int n = 0;
    CHECK(d.feed(stream, [&](ByteView f) {
        CHECK_EQ(std::string(text(f)), "frame " + std::to_string(n));
        n++;
        return true;
    }) == FrameDecoder::Status::Ok);
    CHECK_EQ(n, 50);
}

TEST(frames_refuse_oversize_from_the_header_alone) {
    FrameDecoder d(4096);
    const uint8_t huge[] = {0xFF, 0xFF, 0xFF, 0xFF};   // claims 4 GB; nothing else ever arrives
    int n = 0;
    auto count = [&](ByteView) {
        n++;
        return true;
    };
    CHECK(d.feed(huge, count) == FrameDecoder::Status::TooLarge);
    CHECK_EQ(d.buffered(), size_t(0));
    CHECK(d.feed(framed("x"), count) == FrameDecoder::Status::TooLarge);   // stays failed
    CHECK_EQ(n, 0);

    FrameDecoder exact(16);
    CHECK(exact.feed(framed(std::string(16, 'a')), count) == FrameDecoder::Status::Ok);
    CHECK_EQ(n, 1);
    CHECK(exact.feed(framed(std::string(17, 'a')), count) == FrameDecoder::Status::TooLarge);
    CHECK_EQ(n, 1);

    FrameDecoder zero(16);
    const uint8_t empty[] = {0, 0, 0, 0};
    CHECK(zero.feed(empty, count) == FrameDecoder::Status::Empty);
}

TEST(frames_wait_for_the_rest) {
    FrameDecoder d(64);
    int n = 0;
    const uint8_t first[] = {0, 0, 0, 5, 1, 2};
    const uint8_t rest[] = {3, 4, 5};
    CHECK(d.feed(first, [&](ByteView) { n++; return true; }) == FrameDecoder::Status::Ok);
    CHECK_EQ(n, 0);
    CHECK(d.feed(rest, [&](ByteView f) {
        CHECK_EQ(to_hex(f), "0102030405");
        n++;
        return true;
    }) == FrameDecoder::Status::Ok);
    CHECK_EQ(n, 1);
}

// MARK: crypto

TEST(sha256_hmac_hkdf_known_answers) {
    CHECK_EQ(hexs(crypto::sha256(view("abc"))), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
    CHECK_EQ(hexs(crypto::sha256({})), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855");
    // RFC 4231, cases 1 and 2.
    CHECK_EQ(hexs(crypto::hmac_sha256(Bytes(20, 0x0b), view("Hi There"))),
             "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7");
    CHECK_EQ(hexs(crypto::hmac_sha256(view("Jefe"), view("what do ya want for nothing?"))),
             "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843");
    // RFC 5869, case 1.
    Bytes okm = crypto::hkdf_sha256(Bytes(22, 0x0b), hex("000102030405060708090a0b0c"), hex("f0f1f2f3f4f5f6f7f8f9"), 42);
    CHECK_EQ(to_hex(okm), "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865");
    // RFC 5869, case 3: no salt, no info.
    okm = crypto::hkdf_sha256(Bytes(22, 0x0b), {}, {}, 42);
    CHECK_EQ(to_hex(okm), "8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8");
}

TEST(random_is_not_obviously_broken) {
    Bytes a = crypto::random_bytes(32), b = crypto::random_bytes(32);
    CHECK(a != b);
    CHECK_EQ(a.size(), size_t(32));
    for (int i = 0; i < 2000; i++) CHECK(crypto::random_below(10) < 10);
    CHECK_EQ(crypto::random_below(1), 0u);
    bool seen[6] = {};
    for (int i = 0; i < 600; i++) seen[crypto::random_below(6)] = true;
    for (bool s : seen) CHECK(s);
}

TEST(ecdh_matches_the_vectors) {
    auto ms = crypto::PrivateKey::import(hex(v::mac_static_pub), hex(v::mac_static_priv));
    auto me = crypto::PrivateKey::import(hex(v::mac_ephemeral_pub), hex(v::mac_ephemeral_priv));
    auto ps = crypto::PrivateKey::import(hex(v::pc_static_pub), hex(v::pc_static_priv));
    auto pe = crypto::PrivateKey::import(hex(v::pc_ephemeral_pub), hex(v::pc_ephemeral_priv));
    CHECK(ms && me && ps && pe);
    if (!ms || !me || !ps || !pe) return;
    CHECK_EQ(to_hex(ps->public_key()), v::pc_static_pub);
    CHECK_EQ(to_hex(ps->export_scalar()), v::pc_static_priv);

    // The PC's view of the three agreements...
    CHECK_EQ(hexs(*pe->shared_secret(me->public_key())), v::ee);
    CHECK_EQ(hexs(*ps->shared_secret(me->public_key())), v::es);
    CHECK_EQ(hexs(*pe->shared_secret(ms->public_key())), v::se);
    // ...and the Mac's.
    CHECK_EQ(hexs(*me->shared_secret(pe->public_key())), v::ee);
    CHECK_EQ(hexs(*me->shared_secret(ps->public_key())), v::es);
    CHECK_EQ(hexs(*ms->shared_secret(pe->public_key())), v::se);
}

TEST(generated_keys_agree) {
    auto a = crypto::PrivateKey::generate(), b = crypto::PrivateKey::generate();
    CHECK(a && b);
    if (!a || !b) return;
    CHECK_EQ(a->public_key().size(), crypto::kPublicKeySize);
    CHECK(a->public_key() != b->public_key());
    auto ab = a->shared_secret(b->public_key()), ba = b->shared_secret(a->public_key());
    CHECK(ab && ba && *ab == *ba);
    // A key survives being stored and loaded again.
    Bytes scalar = a->export_scalar();
    auto again = crypto::PrivateKey::import(a->public_key(), scalar);
    CHECK(again && *again->shared_secret(b->public_key()) == *ab);
}

TEST(points_off_the_curve_are_refused) {
    Bytes good = hex(v::mac_static_pub);
    CHECK(crypto::valid_public_key(good));
    auto key = crypto::PrivateKey::generate();
    CHECK(key.has_value());
    if (!key) return;

    Bytes flipped = good;
    flipped[64] ^= 1;   // Y changed: no longer on the curve
    Bytes compressed = good;
    compressed[0] = 0x02;
    Bytes zeros(65, 0);
    zeros[0] = 0x04;
    // X = p, the field prime, is out of range whatever Y is.
    Bytes x_is_p = hex("04ffffffff00000001000000000000000000000000ffffffffffffffffffffffff"
                       "61a2e86d9d493906a1e53d47d7e426f44fb406deb779ca2103a1f9bb68bd35d1");
    Bytes ones(65, 0xFF);
    ones[0] = 0x04;
    Bytes shorter(good.begin(), good.end() - 1);
    Bytes longer = good;
    longer.push_back(0);

    const Bytes* bad[] = {&flipped, &compressed, &zeros, &x_is_p, &ones, &shorter, &longer};
    for (const Bytes* b : bad) {
        CHECK(!crypto::valid_public_key(*b));
        CHECK(!key->shared_secret(*b));
    }
    CHECK(!crypto::valid_public_key({}));
    CHECK(!crypto::PrivateKey::import(flipped, hex(v::mac_static_priv)));
}

TEST(session_keys_match_the_vectors) {
    proto::SessionKeys keys = proto::session_keys(key32(v::ee), key32(v::es), key32(v::se), hex(v::mac_static_pub),
                                                  hex(v::mac_ephemeral_pub), hex(v::pc_static_pub),
                                                  hex(v::pc_ephemeral_pub));
    CHECK_EQ(hexs(keys.mac_to_pc), v::key_mac_to_pc);
    CHECK_EQ(hexs(keys.pc_to_mac), v::key_pc_to_mac);
}

TEST(sealed_frames_match_the_vectors) {
    crypto::Aead mac_to_pc(key32(v::key_mac_to_pc)), pc_to_mac(key32(v::key_pc_to_mac));
    CHECK(mac_to_pc.valid() && pc_to_mac.valid());
    Bytes f0 = mac_to_pc.seal(0, view(v::plaintext_mac_to_pc));
    Bytes f1 = mac_to_pc.seal(1, view(v::plaintext_mac_to_pc));
    CHECK_EQ(to_hex(f0), v::sealed_mac_to_pc_counter0);
    CHECK_EQ(to_hex(f1), v::sealed_mac_to_pc_counter1);
    CHECK_EQ(to_hex(pc_to_mac.seal(0, view(v::plaintext_pc_to_mac))), v::sealed_pc_to_mac_counter0);

    Bytes plain;
    CHECK(mac_to_pc.open(0, f0, plain));
    CHECK_EQ(std::string(text(plain)), v::plaintext_mac_to_pc);
    CHECK(!mac_to_pc.open(1, f0, plain));          // replayed or reordered: wrong counter
    CHECK(plain.empty());
    CHECK(!pc_to_mac.open(0, f0, plain));          // wrong direction
    for (size_t i = 0; i < f0.size(); i++) {       // any flipped bit, in the text or the tag
        Bytes tampered = f0;
        tampered[i] ^= 0x01;
        CHECK(!mac_to_pc.open(0, tampered, plain));
    }
    Bytes truncated(f0.begin(), f0.end() - 1);
    CHECK(!mac_to_pc.open(0, truncated, plain));
    CHECK(!mac_to_pc.open(0, Bytes{1, 2, 3}, plain));   // shorter than a tag
    CHECK(!mac_to_pc.open(0, {}, plain));
}

TEST(pairing_matches_the_vectors) {
    Bytes mac_key = hex(v::mac_static_pub), pc_key = hex(v::pc_static_pub);
    Bytes na = hex(v::pair_mac_nonce), nb = hex(v::pair_pc_nonce);
    CHECK_EQ(hexs(proto::pair_commitment(nb, pc_key, mac_key)), v::pair_commitment);
    crypto::Key32 t = proto::pair_transcript(mac_key, pc_key, na, nb);
    CHECK_EQ(hexs(t), v::pair_transcript);
    CHECK_EQ(proto::pair_check(t), v::pair_check);
    CHECK_EQ(hexs(proto::pair_confirm(t, proto::Side::PC, v::pair_secret)), v::pair_confirm_pc);
    CHECK_EQ(hexs(proto::pair_confirm(t, proto::Side::Mac, v::pair_secret)), v::pair_confirm_mac);
    CHECK_EQ(proto::fingerprint(pc_key), v::pc_fingerprint);
    CHECK_EQ(proto::fingerprint(mac_key), v::mac_fingerprint);
    // The check always has six digits, leading zeros included.
    crypto::Key32 small{};
    small[3] = 7;
    CHECK_EQ(proto::pair_check(small), "000007");
}

// MARK: protocol pieces

static std::optional<proto::SetCommand> set_from(std::string_view json) {
    json::Value m;
    if (!json::parse(json, m)) return std::nullopt;
    return proto::parse_set(m);
}

TEST(set_commands_are_validated) {
    auto c = set_from(R"({"t":"set","target":"session","id":"s1a2","volume":0.4})");
    CHECK(c && c->target == proto::SetCommand::Target::Session && c->id == "s1a2" && *c->volume == 0.4 && !c->muted);
    c = set_from(R"({"t":"set","target":"device","id":"d1","muted":true,"default":true})");
    CHECK(c && c->target == proto::SetCommand::Target::Device && *c->muted && c->make_default);
    c = set_from(R"({"t":"set","target":"sonar","id":"chatRender","volume":7})");
    CHECK(c && *c->volume == 1.0);                                   // clamped
    c = set_from(R"({"t":"set","target":"session","id":"x","volume":-3})");
    CHECK(c && *c->volume == 0.0);
    c = set_from(R"({"t":"set","target":"chatmix","value":-9})");
    CHECK(c && c->target == proto::SetCommand::Target::ChatMix && *c->value == -1.0);

    CHECK(!set_from(R"({"t":"set"})"));
    CHECK(!set_from(R"({"t":"set","target":"process","id":"x","volume":1})"));   // no such target
    CHECK(!set_from(R"({"t":"set","target":"session","volume":1})"));            // no id
    CHECK(!set_from(R"({"t":"set","target":"session","id":"","volume":1})"));
    CHECK(!set_from(R"({"t":"set","target":"session","id":"x"})"));              // nothing to do
    CHECK(!set_from(R"({"t":"set","target":"session","id":"x","volume":"1"})")); // wrong type
    CHECK(!set_from(R"({"t":"set","target":"session","id":"../x","volume":1})"));
    CHECK(!set_from(R"({"t":"set","target":"session","id":"a b","volume":1})"));
    CHECK(!set_from(R"({"t":"set","target":"session","id":7,"volume":1})"));
    CHECK(!set_from(R"({"t":"set","target":"chatmix"})"));
    CHECK(!set_from(R"({"t":"set","target":"session","id":"x","default":true})"));   // default is for devices
    CHECK(!set_from("{\"t\":\"set\",\"target\":\"session\",\"id\":\"" + std::string(65, 'a') + "\",\"volume\":1}"));
    // Extra fields can't smuggle anything in: they are simply not read.
    c = set_from(R"({"t":"set","target":"session","id":"x","muted":false,"path":"C:\\x","run":"cmd"})");
    CHECK(c && !*c->muted && !c->volume);
}

TEST(names_are_made_safe_to_show) {
    CHECK_EQ(proto::clean_name("Peter's MacBook Pro", "Mac"), "Peter's MacBook Pro");
    CHECK_EQ(proto::clean_name("  Mac\nBook\x07\t ", "Mac"), "MacBook");
    CHECK_EQ(proto::clean_name("", "Mac"), "Mac");
    CHECK_EQ(proto::clean_name("\n\r\t", "Mac"), "Mac");
    CHECK_EQ(proto::clean_name("bad\xFFutf8", "Mac"), "Mac");
    CHECK_EQ(proto::clean_name("caf\xC3\xA9", "Mac"), "caf\xC3\xA9");
    CHECK_EQ(proto::clean_name("a\xC2\x85" "b\xE2\x80\xA8" "c", "Mac"), "abc");   // NEL and line separator
    CHECK_EQ(proto::clean_name(std::string(500, 'x'), "Mac").size(), size_t(64));
    std::string emoji;
    for (int i = 0; i < 100; i++) emoji += "\xF0\x9F\x8E\xA7";
    CHECK_EQ(proto::clean_name(emoji, "Mac").size(), size_t(64 * 4));   // counted in characters, never cut mid-way
}

TEST(pairing_window_rules) {
    proto::PairingGate gate;
    int a = 0, b = 0;
    CHECK(gate.request(&a, 0) == proto::PairingGate::Answer::NotPairing);   // closed
    gate.open(1000);
    CHECK(gate.is_open(1000));
    CHECK(gate.request(&a, 1100) == proto::PairingGate::Answer::Accept);
    CHECK(gate.request(&b, 1200) == proto::PairingGate::Answer::Busy);      // one at a time
    gate.release(&b);                                                        // not the holder: no effect
    CHECK(gate.request(&b, 1300) == proto::PairingGate::Answer::Busy);
    gate.release(&a);
    CHECK(gate.request(&b, 1400) == proto::PairingGate::Answer::Accept);
    gate.release(&b);
    CHECK(gate.request(&a, 1500) == proto::PairingGate::Answer::Accept);
    gate.release(&a);
    CHECK(gate.exhausted());
    CHECK(gate.request(&a, 1600) == proto::PairingGate::Answer::NotPairing);   // three per opening
    gate.open(2000);
    CHECK(!gate.exhausted());
    CHECK(gate.request(&a, 2100) == proto::PairingGate::Answer::Accept);
    gate.release(&a);
    CHECK(gate.is_open(2000 + proto::kPairWindowLifetime - 1));
    CHECK(!gate.is_open(2000 + proto::kPairWindowLifetime));                   // closes itself
    CHECK(gate.request(&a, 2000 + proto::kPairWindowLifetime) == proto::PairingGate::Answer::NotPairing);
    CHECK_EQ(gate.remaining(2000 + proto::kPairWindowLifetime - 250), uint64_t(250));
}

TEST(abuse_limits) {
    using L = proto::AbuseLimiter;
    {
        L l;   // two at once per address, eight overall
        CHECK(l.admit("a", 0));
        CHECK(l.admit("a", 1));
        CHECK(!l.admit("a", 2));
        l.closed("a");
        CHECK(l.admit("a", 3));
        CHECK(l.admit("b", 4) && l.admit("b", 4));
        CHECK(l.admit("c", 4) && l.admit("c", 4));
        CHECK(l.admit("d", 4) && l.admit("d", 4));
        CHECK_EQ(l.open_connections(), 8);
        CHECK(!l.admit("e", 5));
    }
    {
        L l;   // six new connections per address per ten seconds
        for (int i = 0; i < 6; i++) {
            CHECK(l.admit("a", 100 + i));
            l.closed("a");
        }
        CHECK(!l.admit("a", 200));
        CHECK(l.admit("b", 200));          // others are unaffected
        CHECK(l.admit("a", 100 + L::kWindow));
    }
    {
        L l;   // thirty new connections overall per ten seconds
        int admitted = 0;
        for (int i = 0; i < 40; i++) {
            std::string address = "host" + std::to_string(i);
            if (l.admit(address, 50)) {
                admitted++;
                l.closed(address);
            }
        }
        CHECK_EQ(admitted, 30);
        CHECK(l.admit("later", 50 + L::kWindow));
    }
    {
        L l;   // five failures in a minute: ignored for a minute, then twice as long each time
        uint64_t now = 0;
        auto fail_once = [&] {
            bool in = l.admit("a", now);
            if (in) {
                l.auth_failed("a", now);
                l.closed("a");
            }
            now += 11'000;   // spaced out so the connection-rate limit doesn't interfere
            return in;
        };
        for (int i = 0; i < 5; i++) CHECK(fail_once());
        CHECK(l.blocked("a", now));
        CHECK(!l.admit("a", now));
        CHECK(l.admit("b", now));
        l.closed("b");
        uint64_t blocked_at = now - 11'000;
        CHECK(l.blocked("a", blocked_at + L::kFirstBlock - 1));
        CHECK(!l.blocked("a", blocked_at + L::kFirstBlock));
        now = blocked_at + L::kFirstBlock;
        for (int i = 0; i < 5; i++) CHECK(fail_once());
        blocked_at = now - 11'000;
        CHECK(l.blocked("a", blocked_at + 2 * L::kFirstBlock - 1));   // doubled
        CHECK(!l.blocked("a", blocked_at + 2 * L::kFirstBlock));
        l.clear_blocks();                                              // the owner opened "Pair a Mac"
        CHECK(!l.blocked("a", blocked_at + 1));
    }
    {
        L l;   // a success wipes the slate
        for (int i = 0; i < 4; i++) {
            CHECK(l.admit("a", i * 11'000));
            l.auth_failed("a", i * 11'000);
            l.closed("a");
        }
        l.auth_ok("a");
        CHECK(l.admit("a", 50'000));
        l.auth_failed("a", 50'000);
        CHECK(!l.blocked("a", 50'001));
    }
    {
        L l;   // the table of addresses can't grow without bound
        for (int i = 0; i < 5000; i++) {
            std::string address = "h" + std::to_string(i);
            uint64_t now = uint64_t(i) * 400;   // slow enough to stay under the overall rate
            if (l.admit(address, now)) l.closed(address);
        }
        CHECK(l.admit("fresh", 5000 * 400 + 100000));
    }
}

// MARK: the connection state machine

namespace {

struct MockHost : PeerHost {
    crypto::PrivateKey key = std::move(*crypto::PrivateKey::import(hex(v::pc_static_pub), hex(v::pc_static_priv)));
    std::vector<Bytes> paired;
    proto::PairingGate gate;
    uint64_t now = 0;
    Peer* ready = nullptr;
    std::vector<PairEnd> ends;
    int sessions = 0, sub_changes = 0;
    std::vector<proto::SetCommand> commands;
    std::string info = R"({"t":"info","host":"TEST-PC","cores":16})";

    const crypto::PrivateKey& identity() override { return key; }
    std::string pc_name() override { return "TEST-PC"; }
    std::string info_message() override { return info; }
    bool is_paired(ByteView k) override {
        for (const Bytes& p : paired)
            if (ct_equal(p, k)) return true;
        return false;
    }
    proto::PairingGate::Answer pairing_request(Peer& peer) override { return gate.request(&peer, now); }
    void pairing_ready(Peer& peer) override { ready = &peer; }
    void pairing_ended(Peer& peer, PairEnd how) override {
        gate.release(&peer);
        ends.push_back(how);
        if (how == PairEnd::Paired) paired.push_back(peer.mac_key());
        if (ready == &peer) ready = nullptr;
    }
    void session_started(Peer&) override { sessions++; }
    void subscriptions_changed(Peer&) override { sub_changes++; }
    void command(Peer&, const proto::SetCommand& c) override { commands.push_back(c); }
};

/// Collects the frames a Peer queued for the network.
struct Wire {
    FrameDecoder decoder{2 * 1024 * 1024};
    std::deque<Bytes> frames;

    void drain(Peer& p) {
        decoder.feed(p.outbox(), [&](ByteView f) {
            frames.emplace_back(f.begin(), f.end());
            return true;
        });
        p.outbox().clear();
    }
    Bytes pop() {
        CHECK(!frames.empty());
        if (frames.empty()) return {};
        Bytes f = std::move(frames.front());
        frames.pop_front();
        return f;
    }
    json::Value pop_json() {
        Bytes f = pop();
        json::Value m;
        CHECK(json::parse(text(f), m));
        return m;
    }
};

static std::string field(const json::Value& m, const char* key) {
    const std::string* s = m.string_at(key);
    return s ? *s : std::string("<missing>");
}

static Bytes b64(const json::Value& m, const char* key) {
    Bytes out;
    const std::string* s = m.string_at(key);
    CHECK(s && base64_decode(*s, out, 4096));
    return out;
}

/// Plays the Mac's part with the vector keys.
struct MacSim {
    crypto::PrivateKey identity = std::move(*crypto::PrivateKey::import(hex(v::mac_static_pub), hex(v::mac_static_priv)));
    crypto::PrivateKey ephemeral =
        std::move(*crypto::PrivateKey::import(hex(v::mac_ephemeral_pub), hex(v::mac_ephemeral_priv)));
    crypto::Aead seal, open;
    uint64_t sent = 0, received = 0;

    std::string hello(int version = 1) const {
        json::Writer w;
        w.begin_object()
            .field("t", "hello")
            .field("v", version)
            .field("id", base64_encode(identity.public_key()))
            .field("e", base64_encode(ephemeral.public_key()))
            .end_object();
        return w.take();
    }
    std::string pair_hello(std::string_view name = "Peter's MacBook Pro") const {
        json::Writer w;
        w.begin_object()
            .field("t", "pair-hello")
            .field("v", 1)
            .field("id", base64_encode(identity.public_key()))
            .field("name", name)
            .end_object();
        return w.take();
    }
    void derive(const json::Value& pc_hello) {
        Bytes pc_static = b64(pc_hello, "id"), pc_ephemeral = b64(pc_hello, "e");
        auto ee = ephemeral.shared_secret(pc_ephemeral);
        auto es = ephemeral.shared_secret(pc_static);
        auto se = identity.shared_secret(pc_ephemeral);
        CHECK(ee && es && se);
        if (!ee || !es || !se) return;
        proto::SessionKeys keys = proto::session_keys(*ee, *es, *se, identity.public_key(), ephemeral.public_key(),
                                                      pc_static, pc_ephemeral);
        seal = crypto::Aead(keys.mac_to_pc);
        open = crypto::Aead(keys.pc_to_mac);
    }
    Bytes frame(std::string_view json) { return FrameDecoder::encode(seal.seal(sent++, view(json))); }
    std::string read(ByteView sealed) {
        Bytes plain;
        CHECK(open.open(received, sealed, plain));
        received++;
        return std::string(text(plain));
    }
};

/// A paired Mac with the handshake done, up to (not including) its first sealed frame.
struct Handshake {
    MockHost host;
    MacSim mac;
    Wire wire;
    std::unique_ptr<Peer> peer;
    std::string info;

    Handshake() {
        host.paired.push_back(hex(v::mac_static_pub));
        peer = std::make_unique<Peer>(host, 0);
        peer->receive(framed(mac.hello()), 10);
        wire.drain(*peer);
        json::Value hello = wire.pop_json();
        CHECK_EQ(field(hello, "t"), "hello");
        CHECK_EQ(*hello.number_at("v"), 1.0);
        CHECK_EQ(to_hex(b64(hello, "id")), v::pc_static_pub);
        mac.derive(hello);
        info = mac.read(wire.pop());
    }
    void say(std::string_view json, uint64_t now = 20) {
        peer->receive(mac.frame(json), now);
        wire.drain(*peer);
    }
    std::string hear() { return mac.read(wire.pop()); }
};

}  // namespace

TEST(session_handshake_and_messages) {
    Handshake h;
    CHECK_EQ(h.info, h.host.info);                         // the first sealed frame is `info`
    CHECK(h.peer->state() == Peer::State::AwaitFirstSealed);
    CHECK_EQ(h.host.sessions, 0);                          // not a session until the Mac proves itself
    CHECK(!h.peer->send(R"({"t":"stats"})"));              // and nothing more is sent before that
    CHECK(h.wire.frames.empty());

    h.say(R"({"t":"sub","stats":true,"audio":true})");
    CHECK(h.peer->in_session());
    CHECK_EQ(h.host.sessions, 1);
    CHECK_EQ(h.host.sub_changes, 1);
    CHECK(h.peer->subscriptions().stats && h.peer->subscriptions().audio && !h.peer->subscriptions().levels);
    h.say(R"({"t":"sub","stats":true,"audio":true})");
    CHECK_EQ(h.host.sub_changes, 1);                       // unchanged: no event

    h.say(R"({"t":"ping","ts":1796637890.123456})");
    CHECK_EQ(h.hear(), R"({"t":"pong","ts":1796637890.123456})");   // echoed exactly
    h.say(R"({"t":"ping"})");
    CHECK_EQ(h.hear(), R"({"t":"pong"})");

    h.say(R"({"t":"set","target":"session","id":"abc","volume":2.5,"muted":true})");
    CHECK_EQ(h.host.commands.size(), size_t(1));
    CHECK(h.host.commands[0].id == "abc" && *h.host.commands[0].volume == 1.0 && *h.host.commands[0].muted);
    h.say(R"({"t":"set","target":"shell","id":"abc","volume":1})");
    h.say(R"({"t":"run","cmd":"calc.exe"})");
    h.say(R"({"t":"future-thing","x":[1,2,3]})");
    CHECK_EQ(h.host.commands.size(), size_t(1));           // unknown things do nothing
    CHECK(h.peer->in_session());

    CHECK(h.peer->send(R"({"t":"stats","cpu":0.5})"));
    h.wire.drain(*h.peer);
    CHECK_EQ(h.hear(), R"({"t":"stats","cpu":0.5})");
    CHECK(!h.peer->send(std::string(proto::kMaxFrameToMac, 'x')));   // would be refused by the Mac
    CHECK(h.peer->in_session());
    CHECK(!h.peer->auth_failed());
}

TEST(session_needs_a_paired_mac) {
    MockHost host;   // nothing paired
    MacSim mac;
    Wire wire;
    Peer peer(host, 0);
    peer.receive(framed(mac.hello()), 10);
    wire.drain(peer);
    json::Value reply = wire.pop_json();
    CHECK_EQ(field(reply, "t"), "error");
    CHECK_EQ(field(reply, "code"), "unknown-device");
    CHECK(wire.frames.empty());         // no hello, no info: no key material was produced for it
    CHECK(peer.closed());
    CHECK(peer.auth_failed());
    CHECK_EQ(host.sessions, 0);
}

TEST(session_rejects_bad_hellos) {
    MacSim mac;
    {
        MockHost host;
        host.paired.push_back(mac.identity.public_key());
        Wire wire;
        Peer peer(host, 0);
        peer.receive(framed(mac.hello(2)), 10);
        wire.drain(peer);
        CHECK_EQ(field(wire.pop_json(), "code"), "version");
        CHECK(peer.closed() && !peer.auth_failed());
    }
    {
        MockHost host;   // no version at all is treated the same way
        Wire wire;
        Peer peer(host, 0);
        peer.receive(framed(R"({"t":"hello"})"), 10);
        wire.drain(peer);
        CHECK_EQ(field(wire.pop_json(), "code"), "version");
        CHECK(peer.closed());
    }
    {
        // The paired key with an ephemeral key that is not on the curve.
        MockHost host;
        host.paired.push_back(mac.identity.public_key());
        Wire wire;
        Peer peer(host, 0);
        Bytes bad = mac.ephemeral.public_key();
        bad[40] ^= 0x10;
        json::Writer w;
        w.begin_object().field("t", "hello").field("v", 1).field("id", base64_encode(mac.identity.public_key()))
            .field("e", base64_encode(bad)).end_object();
        peer.receive(framed(w.str()), 10);
        wire.drain(peer);
        CHECK_EQ(field(wire.pop_json(), "code"), "bad-request");
        CHECK(peer.closed() && peer.auth_failed());
        CHECK_EQ(host.sessions, 0);
    }
    const char* malformed[] = {
        R"({"t":"hello","v":1})",
        R"({"t":"hello","v":1,"id":"AAAA","e":"AAAA"})",
        R"({"t":"hello","v":1,"id":5,"e":true})",
        R"({"v":1})",
        R"({"t":"set","target":"session","id":"x","volume":1})",   // a command before any handshake
        R"({"t":"sub","stats":true})",
        R"({"t":"pair-nonce","n":"AAAAAAAAAAAAAAAAAAAAAA=="})",   // pairing step out of order
        R"({"t":"pair-confirm","m":"AAAA"})",
        R"({"t":"pair-cancel"})",
        "not json at all",
        "[1,2,3]",
    };
    for (const char* text : malformed) {
        MockHost host;
        host.paired.push_back(mac.identity.public_key());
        host.gate.open(0);
        Wire wire;
        Peer peer(host, 0);
        peer.receive(framed(text), 10);
        wire.drain(peer);
        if (!peer.closed() || !peer.auth_failed() || host.sessions != 0 || !host.commands.empty() || !host.ends.empty())
            test::fail(__FILE__, __LINE__, std::string("mishandled: ") + text);
        CHECK_EQ(field(wire.pop_json(), "code"), "bad-request");
    }
}

TEST(first_sealed_frame_must_prove_the_key) {
    {
        Handshake h;   // a plain-text command instead of a sealed frame
        h.peer->receive(framed(R"({"t":"set","target":"session","id":"x","volume":1})"), 20);
        CHECK(h.peer->closed() && h.peer->auth_failed());
        CHECK(h.host.commands.empty());
        CHECK_EQ(h.host.sessions, 0);
    }
    {
        Handshake h;   // sealed under the wrong key
        crypto::Aead wrong(key32(v::key_mac_to_pc));
        h.peer->receive(FrameDecoder::encode(wrong.seal(0, view(R"({"t":"sub","stats":true})"))), 20);
        CHECK(h.peer->closed() && h.peer->auth_failed());
        CHECK_EQ(h.host.sessions, 0);
    }
    {
        Handshake h;   // says nothing: dropped after five seconds
        h.peer->tick(10 + proto::kFirstSealedDeadline - 1);
        CHECK(!h.peer->closed());
        h.peer->tick(10 + proto::kFirstSealedDeadline);
        CHECK(h.peer->closed() && h.peer->auth_failed());
    }
    {
        Handshake h;   // hangs up instead
        h.peer->connection_lost();
        CHECK(h.peer->closed() && h.peer->auth_failed());
    }
}

TEST(session_drops_replays_tampering_and_floods) {
    {
        Handshake h;
        Bytes first = h.mac.frame(R"({"t":"sub","stats":true})");
        h.peer->receive(first, 20);
        CHECK(h.peer->in_session());
        h.peer->receive(first, 21);     // the same frame again
        CHECK(h.peer->closed());
        CHECK_EQ(h.host.sub_changes, 1);
    }
    {
        Handshake h;
        h.say(R"({"t":"sub","stats":true})");
        Bytes a = h.mac.frame(R"({"t":"set","target":"session","id":"a","volume":0.1})");
        Bytes b = h.mac.frame(R"({"t":"set","target":"session","id":"b","volume":0.2})");
        h.peer->receive(b, 22);         // out of order
        CHECK(h.peer->closed());
        CHECK(h.host.commands.empty());
        (void)a;
    }
    {
        Handshake h;
        h.say(R"({"t":"sub","stats":true})");
        Bytes frame = h.mac.frame(R"({"t":"set","target":"session","id":"a","volume":0.1})");
        frame[10] ^= 0x40;
        h.peer->receive(frame, 22);
        CHECK(h.peer->closed());
        CHECK(h.host.commands.empty());
    }
    {
        Handshake h;   // valid encryption around something that is not a message
        h.say(R"({"t":"sub","stats":true})");
        h.say("garbage");
        CHECK(h.peer->closed());
    }
    {
        Handshake h;   // 200 frames a second is the limit
        h.say(R"({"t":"sub","stats":true})", 1000);
        for (int i = 0; i < 200; i++) h.say(R"({"t":"ping"})", 1000);
        CHECK(h.peer->in_session());
        h.say(R"({"t":"ping"})", 1000);
        CHECK(h.peer->closed());
    }
    {
        Handshake h;   // ...and a steady 100 a second is fine for a long time
        h.say(R"({"t":"sub","stats":true})", 1000);
        for (int i = 0; i < 2000; i++) h.say(R"({"t":"ping"})", 1000 + uint64_t(i) * 10);
        CHECK(h.peer->in_session());
    }
    {
        Handshake h;   // a frame over 4 KiB is refused by its header
        h.say(R"({"t":"sub","stats":true})");
        const uint8_t header[] = {0, 0, 0x10, 0x01};
        h.peer->receive(header, 30);
        CHECK(h.peer->closed());
    }
    {
        Handshake h;   // silent for 30 seconds
        h.say(R"({"t":"sub","stats":true})", 1000);
        h.peer->tick(1000 + proto::kSessionIdle - 1);
        CHECK(h.peer->in_session());
        h.peer->tick(1000 + proto::kSessionIdle);
        CHECK(h.peer->closed());
        CHECK(!h.peer->auth_failed());
    }
}

TEST(hello_must_arrive_in_time) {
    MockHost host;
    Peer peer(host, 1000);
    peer.tick(1000 + proto::kHelloDeadline - 1);
    CHECK(!peer.closed());
    peer.tick(1000 + proto::kHelloDeadline);
    CHECK(peer.closed() && peer.auth_failed());
    peer.receive(framed(R"({"t":"hello"})"), 5000);   // too late: ignored
    CHECK(peer.outbox().empty());
}

namespace {

/// Runs pairing up to the point where the PC waits for the code.
struct PairingRun {
    MockHost host;
    MacSim mac;
    Wire wire;
    std::unique_ptr<Peer> peer;
    Bytes mac_nonce = hex(v::pair_mac_nonce);
    crypto::Key32 transcript{};
    std::string check;

    PairingRun() {
        host.gate.open(0);
        peer = std::make_unique<Peer>(host, 0);
        peer->receive(framed(mac.pair_hello()), 10);
        wire.drain(*peer);
        json::Value commit = wire.pop_json();
        CHECK_EQ(field(commit, "t"), "pair-commit");
        CHECK_EQ(field(commit, "name"), "TEST-PC");
        Bytes pc_key = b64(commit, "id");
        CHECK_EQ(to_hex(pc_key), v::pc_static_pub);
        Bytes commitment = b64(commit, "c");
        CHECK(host.ready == nullptr);   // not ready for a code before the nonces are exchanged

        json::Writer w;
        w.begin_object().field("t", "pair-nonce").field("n", base64_encode(mac_nonce)).end_object();
        peer->receive(framed(w.str()), 20);
        wire.drain(*peer);
        json::Value reveal = wire.pop_json();
        CHECK_EQ(field(reveal, "t"), "pair-nonce");
        Bytes pc_nonce = b64(reveal, "n");
        CHECK_EQ(pc_nonce.size(), proto::kNonceSize);
        // What the Mac checks: the PC really committed to this nonce before seeing ours.
        CHECK(ct_equal(proto::pair_commitment(pc_nonce, pc_key, mac.identity.public_key()), commitment));
        transcript = proto::pair_transcript(mac.identity.public_key(), pc_key, mac_nonce, pc_nonce);
        check = proto::pair_check(transcript);
        CHECK(host.ready == peer.get());
        CHECK(peer->state() == Peer::State::PairAwaitCode);
        CHECK_EQ(peer->mac_name(), "Peter's MacBook Pro");
    }
    std::string confirm(proto::Side side, std::string_view secret) {
        json::Writer w;
        w.begin_object().field("t", "pair-confirm").field("m", base64_encode(proto::pair_confirm(transcript, side, secret)))
            .end_object();
        return w.take();
    }
};

}  // namespace

TEST(pairing_happy_path) {
    PairingRun p;
    CHECK(p.peer->submit_pairing_code(p.check + "357716", 5000) == Peer::CodeResult::Accepted);
    p.wire.drain(*p.peer);
    json::Value proof = p.wire.pop_json();
    CHECK_EQ(field(proof, "t"), "pair-confirm");
    // What the Mac checks: the PC knows the six digits that were never sent.
    CHECK(ct_equal(b64(proof, "m"), proto::pair_confirm(p.transcript, proto::Side::PC, "357716")));
    CHECK(p.host.paired.empty());                       // nothing is stored yet
    CHECK(p.host.ends.empty());

    p.peer->receive(framed(p.confirm(proto::Side::Mac, "357716")), 5100);
    CHECK_EQ(p.host.ends.size(), size_t(1));
    CHECK(p.host.ends[0] == PairEnd::Paired);
    CHECK_EQ(p.host.paired.size(), size_t(1));
    CHECK_EQ(to_hex(p.host.paired[0]), v::mac_static_pub);
    CHECK(p.peer->closed() && !p.peer->auth_failed());
    CHECK(p.host.gate.holder() == nullptr);

    // And now the Mac can start a session.
    Wire wire;
    Peer session(p.host, 6000);
    session.receive(framed(p.mac.hello()), 6010);
    wire.drain(session);
    CHECK_EQ(field(wire.pop_json(), "t"), "hello");
}

TEST(pairing_needs_the_window_open) {
    MacSim mac;
    {
        MockHost host;   // window closed
        Wire wire;
        Peer peer(host, 0);
        peer.receive(framed(mac.pair_hello()), 10);
        wire.drain(peer);
        CHECK_EQ(field(wire.pop_json(), "code"), "not-pairing");
        CHECK(peer.closed() && !peer.auth_failed());
        CHECK(host.ends.empty());
    }
    {
        PairingRun first;   // one exchange at a time
        Wire wire;
        Peer second(first.host, 100);
        second.receive(framed(first.mac.pair_hello("Another Mac")), 110);
        wire.drain(second);
        CHECK_EQ(field(wire.pop_json(), "code"), "busy");
        CHECK(second.closed());
        CHECK(first.peer->state() == Peer::State::PairAwaitCode);   // the first is undisturbed
        CHECK(first.host.ready == first.peer.get());
    }
    {
        MockHost host;   // the window closed itself after five minutes
        host.gate.open(0);
        host.now = proto::kPairWindowLifetime;
        Wire wire;
        Peer peer(host, host.now);
        peer.receive(framed(mac.pair_hello()), host.now + 10);
        wire.drain(peer);
        CHECK_EQ(field(wire.pop_json(), "code"), "not-pairing");
    }
}

TEST(pairing_wrong_first_half_can_be_retyped_three_times) {
    PairingRun p;
    std::string wrong = p.check == "000000" ? "111111" : "000000";
    CHECK(p.peer->submit_pairing_code(wrong + "357716", 1000) == Peer::CodeResult::Mismatch);
    CHECK(p.peer->submit_pairing_code("12345", 1000) == Peer::CodeResult::Mismatch);       // too short
    p.wire.drain(*p.peer);
    CHECK(p.wire.frames.empty());                    // nothing about the secret has left the PC
    CHECK(p.peer->state() == Peer::State::PairAwaitCode);
    CHECK(p.peer->submit_pairing_code(wrong + "357716", 1000) == Peer::CodeResult::MismatchFinal);
    p.wire.drain(*p.peer);
    json::Value cancel = p.wire.pop_json();
    CHECK_EQ(field(cancel, "t"), "pair-cancel");
    CHECK_EQ(field(cancel, "code"), "wrong-code");
    CHECK(p.host.ends.size() == 1 && p.host.ends[0] == PairEnd::WrongCode);
    CHECK(p.host.paired.empty());
    CHECK(p.peer->submit_pairing_code(p.check + "357716", 1000) == Peer::CodeResult::NotWaiting);
}

TEST(pairing_wrong_secret_fails_on_both_sides) {
    {
        PairingRun p;   // typed the last six digits wrong: the Mac refuses our proof
        CHECK(p.peer->submit_pairing_code(p.check + "000000", 1000) == Peer::CodeResult::Accepted);
        p.wire.drain(*p.peer);
        json::Value proof = p.wire.pop_json();
        CHECK(!ct_equal(b64(proof, "m"), proto::pair_confirm(p.transcript, proto::Side::PC, "357716")));
        p.peer->receive(framed(R"({"t":"pair-cancel","code":"wrong-code"})"), 1100);
        CHECK(p.host.ends.size() == 1 && p.host.ends[0] == PairEnd::WrongCode);
        CHECK(p.host.paired.empty());
        // One proof per exchange: the code can't be tried again on this connection.
        CHECK(p.peer->submit_pairing_code(p.check + "357716", 1200) == Peer::CodeResult::NotWaiting);
    }
    {
        PairingRun p;   // a "Mac" that doesn't know the secret can't finish
        CHECK(p.peer->submit_pairing_code(p.check + "357716", 1000) == Peer::CodeResult::Accepted);
        p.wire.drain(*p.peer);
        p.wire.pop();
        p.peer->receive(framed(p.confirm(proto::Side::Mac, "357717")), 1100);
        p.wire.drain(*p.peer);
        CHECK_EQ(field(p.wire.pop_json(), "code"), "wrong-code");
        CHECK(p.host.ends.size() == 1 && p.host.ends[0] == PairEnd::WrongCode);
        CHECK(p.host.paired.empty());
        CHECK(p.peer->auth_failed());
    }
    {
        PairingRun p;   // replaying the PC's own proof back at it doesn't work either
        CHECK(p.peer->submit_pairing_code(p.check + "357716", 1000) == Peer::CodeResult::Accepted);
        p.peer->receive(framed(p.confirm(proto::Side::PC, "357716")), 1100);
        CHECK(p.host.ends.size() == 1 && p.host.ends[0] == PairEnd::WrongCode);
        CHECK(p.host.paired.empty());
    }
    {
        PairingRun p;   // a confirm before the code was typed is out of order
        p.peer->receive(framed(p.confirm(proto::Side::Mac, "357716")), 1100);
        CHECK(p.host.ends.size() == 1 && p.host.ends[0] == PairEnd::Aborted);
        CHECK(p.host.paired.empty());
    }
}

TEST(pairing_cancel_timeout_and_disconnect) {
    {
        PairingRun p;
        p.peer->receive(framed(R"({"t":"pair-cancel","code":"cancelled"})"), 1000);
        CHECK(p.host.ends.size() == 1 && p.host.ends[0] == PairEnd::CancelledByMac);
        CHECK(p.host.gate.holder() == nullptr);
    }
    {
        PairingRun p;   // "wrong-code" from the Mac means nothing before our proof was sent
        p.peer->receive(framed(R"({"t":"pair-cancel","code":"wrong-code"})"), 1000);
        CHECK(p.host.ends.size() == 1 && p.host.ends[0] == PairEnd::CancelledByMac);
    }
    {
        PairingRun p;   // nobody types the code for two minutes
        p.peer->tick(20 + proto::kPairCodeDeadline - 1);
        CHECK(p.host.ends.empty());
        p.peer->tick(20 + proto::kPairCodeDeadline);
        p.wire.drain(*p.peer);
        CHECK_EQ(field(p.wire.pop_json(), "code"), "timeout");
        CHECK(p.host.ends.size() == 1 && p.host.ends[0] == PairEnd::TimedOut);
    }
    {
        PairingRun p;
        p.peer->connection_lost();
        CHECK(p.host.ends.size() == 1 && p.host.ends[0] == PairEnd::Disconnected);
        CHECK(p.host.gate.holder() == nullptr);
    }
    {
        PairingRun p;   // cancelled on the PC
        p.peer->cancel_pairing();
        p.wire.drain(*p.peer);
        CHECK_EQ(field(p.wire.pop_json(), "code"), "cancelled");
        CHECK(p.host.ends.size() == 1 && p.host.ends[0] == PairEnd::Aborted);
        p.peer->cancel_pairing();   // twice is harmless
        CHECK_EQ(p.host.ends.size(), size_t(1));
    }
    {
        PairingRun p;   // the Mac never answers our proof
        CHECK(p.peer->submit_pairing_code(p.check + "357716", 1000) == Peer::CodeResult::Accepted);
        p.peer->tick(1000 + proto::kPairConfirmDeadline);
        CHECK(p.host.ends.size() == 1 && p.host.ends[0] == PairEnd::TimedOut);
        CHECK(p.host.paired.empty());
    }
}

TEST(pairing_refuses_a_key_that_is_not_a_point) {
    MockHost host;
    host.gate.open(0);
    Wire wire;
    Peer peer(host, 0);
    Bytes bad = hex(v::mac_static_pub);
    bad[20] ^= 0x04;
    json::Writer w;
    w.begin_object().field("t", "pair-hello").field("v", 1).field("id", base64_encode(bad)).field("name", "Mac").end_object();
    peer.receive(framed(w.str()), 10);
    wire.drain(peer);
    CHECK_EQ(field(wire.pop_json(), "code"), "bad-request");
    CHECK(peer.closed() && peer.auth_failed());
    CHECK(host.ends.empty());                    // it never got as far as the pairing window
    CHECK(host.gate.holder() == nullptr && host.gate.exchanges_used() == 0);
    CHECK(host.paired.empty());
}

TEST(garbage_never_crashes_or_authenticates) {
    // A quick sweep; tests/fuzz.cpp does this for much longer and with smarter inputs.
    uint32_t seed = 12345;
    auto next = [&] {
        seed = seed * 1664525u + 1013904223u;
        return seed >> 8;
    };
    for (int round = 0; round < 3000; round++) {
        MockHost host;
        host.paired.push_back(hex(v::mac_static_pub));
        if (round % 2) host.gate.open(0);
        Peer peer(host, 0);
        size_t length = next() % 300;
        Bytes junk(length);
        for (auto& b : junk) b = static_cast<uint8_t>(next());
        if (round % 3 == 0 && length >= 4) {   // a plausible header so the body gets parsed
            junk[0] = junk[1] = 0;
            junk[2] = 0;
            junk[3] = static_cast<uint8_t>(length - 4);
        }
        peer.receive(junk, 10);
        peer.tick(100000);
        CHECK(!peer.in_session());
        CHECK_EQ(host.sessions, 0);
        CHECK(host.commands.empty());
        CHECK(host.paired.size() == 1);
    }
}

int main() { return test::run_all(); }
