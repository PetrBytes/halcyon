// The cryptography Halcyon Link needs, as a small interface.
//
// Nothing here is implemented by hand in the app: win/crypto_cng.cpp maps every call onto
// Windows CNG (BCrypt). tests/crypto_fake.cpp is a second implementation used only to fuzz
// the parser and state machine on machines without CNG; it is not secure and never ships.
#pragma once

#include <array>
#include <cstdint>
#include <memory>
#include <optional>

#include "bytes.h"

namespace hl::crypto {

using Key32 = std::array<uint8_t, 32>;

constexpr size_t kPublicKeySize = 65;  // 04 || X || Y, uncompressed X9.63
constexpr size_t kScalarSize = 32;
constexpr size_t kTagSize = 16;

/// Cryptographically secure random bytes. Aborts the process if the system RNG fails.
void random_bytes(uint8_t* out, size_t n);
Bytes random_bytes(size_t n);
/// Uniform in [0, bound), without modulo bias.
uint32_t random_below(uint32_t bound);

Key32 sha256(ByteView data);
Key32 hmac_sha256(ByteView key, ByteView data);
/// RFC 5869 with SHA-256. `length` at most 255 * 32.
Bytes hkdf_sha256(ByteView ikm, ByteView salt, ByteView info, size_t length);

/// A P-256 key pair for ECDH.
class PrivateKey {
public:
    PrivateKey();
    ~PrivateKey();
    PrivateKey(PrivateKey&&) noexcept;
    PrivateKey& operator=(PrivateKey&&) noexcept;

    static std::optional<PrivateKey> generate();
    /// From stored material: the public key (65 bytes) and the private scalar (32 bytes).
    static std::optional<PrivateKey> import(ByteView public_key, ByteView scalar);

    bool valid() const { return impl_ != nullptr; }
    const Bytes& public_key() const;
    /// The private scalar, for the encrypted key file. Wipe it after use.
    Bytes export_scalar() const;
    /// ECDH: the shared point's X coordinate, 32 bytes big-endian.
    /// Empty when `peer_public` is not a valid point on the curve.
    std::optional<Key32> shared_secret(ByteView peer_public) const;

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

/// True when `key` is a valid uncompressed P-256 point.
bool valid_public_key(ByteView key);

/// AES-256-GCM with the frame counter as nonce (4 zero bytes, then the counter big-endian).
class Aead {
public:
    Aead();
    explicit Aead(const Key32& key);
    ~Aead();
    Aead(Aead&&) noexcept;
    Aead& operator=(Aead&&) noexcept;

    bool valid() const { return impl_ != nullptr; }
    /// ciphertext || tag
    Bytes seal(uint64_t counter, ByteView plaintext) const;
    /// False when the frame is too short or fails authentication.
    bool open(uint64_t counter, ByteView frame, Bytes& plaintext) const;

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

}  // namespace hl::crypto
