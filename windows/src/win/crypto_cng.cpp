// crypto.h on top of Windows CNG (BCrypt). No cryptography is implemented here: every
// primitive is the operating system's.
#include <windows.h>

#include <bcrypt.h>

#include <algorithm>
#include <cstdlib>
#include <cstring>

#include "../core/crypto.h"

#ifndef NT_SUCCESS
#define NT_SUCCESS(status) (((NTSTATUS)(status)) >= 0)
#endif
#ifndef BCRYPT_KDF_RAW_SECRET
#define BCRYPT_KDF_RAW_SECRET L"TRUNCATE"
#endif

namespace hl::crypto {

namespace {

/// A primitive the OS always provides has failed. Carrying on would mean running without
/// working cryptography, so stop instead.
[[noreturn]] void fatal() {
    FatalAppExitW(0, L"Halcyon Link: Windows cryptography is not available.");
    std::abort();
}

struct Algorithms {
    BCRYPT_ALG_HANDLE sha256 = nullptr;
    BCRYPT_ALG_HANDLE hmac = nullptr;
    BCRYPT_ALG_HANDLE ecdh = nullptr;
    BCRYPT_ALG_HANDLE aes_gcm = nullptr;

    Algorithms() {
        if (!NT_SUCCESS(BCryptOpenAlgorithmProvider(&sha256, BCRYPT_SHA256_ALGORITHM, nullptr, 0))) fatal();
        if (!NT_SUCCESS(BCryptOpenAlgorithmProvider(&hmac, BCRYPT_SHA256_ALGORITHM, nullptr,
                                                    BCRYPT_ALG_HANDLE_HMAC_FLAG)))
            fatal();
        if (!NT_SUCCESS(BCryptOpenAlgorithmProvider(&ecdh, BCRYPT_ECDH_P256_ALGORITHM, nullptr, 0))) fatal();
        if (!NT_SUCCESS(BCryptOpenAlgorithmProvider(&aes_gcm, BCRYPT_AES_ALGORITHM, nullptr, 0))) fatal();
        wchar_t mode[] = BCRYPT_CHAIN_MODE_GCM;
        if (!NT_SUCCESS(BCryptSetProperty(aes_gcm, BCRYPT_CHAINING_MODE, reinterpret_cast<PUCHAR>(mode),
                                          sizeof mode, 0)))
            fatal();
    }
};

const Algorithms& algorithms() {
    static const Algorithms a;
    return a;
}

Key32 hash(BCRYPT_ALG_HANDLE algorithm, ByteView key, ByteView data) {
    static uint8_t nothing = 0;
    BCRYPT_HASH_HANDLE h = nullptr;
    Key32 out{};
    PUCHAR secret = key.empty() ? &nothing : const_cast<PUCHAR>(key.data());
    bool keyed = algorithm == algorithms().hmac;
    if (!NT_SUCCESS(BCryptCreateHash(algorithm, &h, nullptr, 0, keyed ? secret : nullptr,
                                     keyed ? static_cast<ULONG>(key.size()) : 0, 0)))
        fatal();
    if (!data.empty() &&
        !NT_SUCCESS(BCryptHashData(h, const_cast<PUCHAR>(data.data()), static_cast<ULONG>(data.size()), 0)))
        fatal();
    if (!NT_SUCCESS(BCryptFinishHash(h, out.data(), static_cast<ULONG>(out.size()), 0))) fatal();
    BCryptDestroyHash(h);
    return out;
}

constexpr size_t kCoordinate = 32;
constexpr size_t kPublicBlob = sizeof(BCRYPT_ECCKEY_BLOB) + 2 * kCoordinate;
constexpr size_t kPrivateBlob = sizeof(BCRYPT_ECCKEY_BLOB) + 3 * kCoordinate;

/// Imports an uncompressed point as a CNG public key. CNG checks that the point is on
/// the curve; anything else fails here.
BCRYPT_KEY_HANDLE import_public(ByteView key) {
    if (key.size() != kPublicKeySize || key[0] != 0x04) return nullptr;
    uint8_t blob[kPublicBlob];
    BCRYPT_ECCKEY_BLOB header{BCRYPT_ECDH_PUBLIC_P256_MAGIC, kCoordinate};
    std::memcpy(blob, &header, sizeof header);
    std::memcpy(blob + sizeof header, key.data() + 1, 2 * kCoordinate);
    BCRYPT_KEY_HANDLE handle = nullptr;
    if (!NT_SUCCESS(BCryptImportKeyPair(algorithms().ecdh, nullptr, BCRYPT_ECCPUBLIC_BLOB, &handle, blob,
                                        sizeof blob, 0)))
        return nullptr;
    return handle;
}

void nonce_for(uint64_t counter, uint8_t nonce[12]) {
    std::memset(nonce, 0, 4);
    for (int i = 0; i < 8; i++) nonce[4 + i] = static_cast<uint8_t>(counter >> (56 - 8 * i));
}

}  // namespace

void random_bytes(uint8_t* out, size_t n) {
    if (n == 0) return;
    if (!NT_SUCCESS(BCryptGenRandom(nullptr, out, static_cast<ULONG>(n), BCRYPT_USE_SYSTEM_PREFERRED_RNG))) fatal();
}

Key32 sha256(ByteView data) { return hash(algorithms().sha256, {}, data); }

Key32 hmac_sha256(ByteView key, ByteView data) { return hash(algorithms().hmac, key, data); }

// MARK: P-256

struct PrivateKey::Impl {
    BCRYPT_KEY_HANDLE key = nullptr;
    Bytes public_key;
    ~Impl() {
        if (key) BCryptDestroyKey(key);
    }
};

PrivateKey::PrivateKey() = default;
PrivateKey::~PrivateKey() = default;
PrivateKey::PrivateKey(PrivateKey&&) noexcept = default;
PrivateKey& PrivateKey::operator=(PrivateKey&&) noexcept = default;

std::optional<PrivateKey> PrivateKey::generate() {
    auto impl = std::make_unique<Impl>();
    if (!NT_SUCCESS(BCryptGenerateKeyPair(algorithms().ecdh, &impl->key, 256, 0))) return std::nullopt;
    if (!NT_SUCCESS(BCryptFinalizeKeyPair(impl->key, 0))) return std::nullopt;
    uint8_t blob[kPublicBlob];
    ULONG size = 0;
    if (!NT_SUCCESS(BCryptExportKey(impl->key, nullptr, BCRYPT_ECCPUBLIC_BLOB, blob, sizeof blob, &size, 0)) ||
        size != sizeof blob)
        return std::nullopt;
    impl->public_key.reserve(kPublicKeySize);
    impl->public_key.push_back(0x04);
    impl->public_key.insert(impl->public_key.end(), blob + sizeof(BCRYPT_ECCKEY_BLOB), blob + sizeof blob);
    PrivateKey key;
    key.impl_ = std::move(impl);
    return key;
}

std::optional<PrivateKey> PrivateKey::import(ByteView public_key, ByteView scalar) {
    if (public_key.size() != kPublicKeySize || public_key[0] != 0x04 || scalar.size() != kScalarSize)
        return std::nullopt;
    if (!valid_public_key(public_key)) return std::nullopt;
    uint8_t blob[kPrivateBlob];
    BCRYPT_ECCKEY_BLOB header{BCRYPT_ECDH_PRIVATE_P256_MAGIC, kCoordinate};
    std::memcpy(blob, &header, sizeof header);
    std::memcpy(blob + sizeof header, public_key.data() + 1, 2 * kCoordinate);
    std::memcpy(blob + sizeof header + 2 * kCoordinate, scalar.data(), kCoordinate);
    auto impl = std::make_unique<Impl>();
    NTSTATUS status = BCryptImportKeyPair(algorithms().ecdh, nullptr, BCRYPT_ECCPRIVATE_BLOB, &impl->key, blob,
                                          sizeof blob, 0);
    secure_zero(blob, sizeof blob);
    if (!NT_SUCCESS(status)) return std::nullopt;
    impl->public_key.assign(public_key.begin(), public_key.end());
    PrivateKey key;
    key.impl_ = std::move(impl);
    return key;
}

const Bytes& PrivateKey::public_key() const {
    static const Bytes none;
    return impl_ ? impl_->public_key : none;
}

Bytes PrivateKey::export_scalar() const {
    if (!impl_) return {};
    uint8_t blob[kPrivateBlob];
    ULONG size = 0;
    if (!NT_SUCCESS(BCryptExportKey(impl_->key, nullptr, BCRYPT_ECCPRIVATE_BLOB, blob, sizeof blob, &size, 0)) ||
        size != sizeof blob) {
        secure_zero(blob, sizeof blob);
        return {};
    }
    Bytes scalar(blob + sizeof(BCRYPT_ECCKEY_BLOB) + 2 * kCoordinate, blob + sizeof blob);
    secure_zero(blob, sizeof blob);
    return scalar;
}

std::optional<Key32> PrivateKey::shared_secret(ByteView peer_public) const {
    if (!impl_) return std::nullopt;
    BCRYPT_KEY_HANDLE peer = import_public(peer_public);
    if (!peer) return std::nullopt;
    BCRYPT_SECRET_HANDLE secret = nullptr;
    NTSTATUS status = BCryptSecretAgreement(impl_->key, peer, &secret, 0);
    BCryptDestroyKey(peer);
    if (!NT_SUCCESS(status)) return std::nullopt;
    Key32 out{};
    ULONG size = 0;
    status = BCryptDeriveKey(secret, BCRYPT_KDF_RAW_SECRET, nullptr, out.data(), static_cast<ULONG>(out.size()),
                             &size, 0);
    BCryptDestroySecret(secret);
    if (!NT_SUCCESS(status) || size != out.size()) {
        secure_zero(out.data(), out.size());
        return std::nullopt;
    }
    // CNG hands the X coordinate back little-endian; the protocol uses big-endian.
    std::reverse(out.begin(), out.end());
    return out;
}

bool valid_public_key(ByteView key) {
    BCRYPT_KEY_HANDLE handle = import_public(key);
    if (!handle) return false;
    BCryptDestroyKey(handle);
    return true;
}

// MARK: AES-256-GCM

struct Aead::Impl {
    BCRYPT_KEY_HANDLE key = nullptr;
    ~Impl() {
        if (key) BCryptDestroyKey(key);
    }
};

Aead::Aead() = default;
Aead::~Aead() = default;
Aead::Aead(Aead&&) noexcept = default;
Aead& Aead::operator=(Aead&&) noexcept = default;

Aead::Aead(const Key32& key) {
    auto impl = std::make_unique<Impl>();
    if (NT_SUCCESS(BCryptGenerateSymmetricKey(algorithms().aes_gcm, &impl->key, nullptr, 0,
                                              const_cast<PUCHAR>(key.data()), static_cast<ULONG>(key.size()), 0)))
        impl_ = std::move(impl);
}

Bytes Aead::seal(uint64_t counter, ByteView plaintext) const {
    if (!impl_) fatal();
    uint8_t nonce[12];
    nonce_for(counter, nonce);
    Bytes out(plaintext.size() + kTagSize);
    BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO info;
    BCRYPT_INIT_AUTH_MODE_INFO(info);
    info.pbNonce = nonce;
    info.cbNonce = sizeof nonce;
    info.pbTag = out.data() + plaintext.size();
    info.cbTag = kTagSize;
    ULONG written = 0;
    NTSTATUS status = BCryptEncrypt(impl_->key, const_cast<PUCHAR>(plaintext.data()),
                                    static_cast<ULONG>(plaintext.size()), &info, nullptr, 0, out.data(),
                                    static_cast<ULONG>(plaintext.size()), &written, 0);
    if (!NT_SUCCESS(status) || written != plaintext.size()) fatal();
    return out;
}

bool Aead::open(uint64_t counter, ByteView frame, Bytes& plaintext) const {
    plaintext.clear();
    if (!impl_ || frame.size() < kTagSize) return false;
    size_t size = frame.size() - kTagSize;
    uint8_t nonce[12];
    nonce_for(counter, nonce);
    uint8_t tag[kTagSize];
    std::memcpy(tag, frame.data() + size, kTagSize);
    plaintext.resize(size);
    BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO info;
    BCRYPT_INIT_AUTH_MODE_INFO(info);
    info.pbNonce = nonce;
    info.cbNonce = sizeof nonce;
    info.pbTag = tag;
    info.cbTag = kTagSize;
    ULONG written = 0;
    NTSTATUS status =
        BCryptDecrypt(impl_->key, const_cast<PUCHAR>(frame.data()), static_cast<ULONG>(size), &info, nullptr, 0,
                      plaintext.data(), static_cast<ULONG>(size), &written, 0);
    if (!NT_SUCCESS(status) || written != size) {
        // Never hand back bytes that failed authentication.
        secure_zero(plaintext.data(), plaintext.size());
        plaintext.clear();
        return false;
    }
    return true;
}

}  // namespace hl::crypto
