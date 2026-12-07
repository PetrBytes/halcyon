// This PC's identity key and the list of Macs allowed to connect.
//
// Both live in one file encrypted with DPAPI for the signed-in Windows user, so another
// account on the PC, or someone who copies the file elsewhere, can't read the key or add
// themselves to the list.
#pragma once

#include <mutex>
#include <string>
#include <vector>

#include "../core/bytes.h"
#include "../core/crypto.h"

namespace hl {

struct PairedMac {
    Bytes key;  // the Mac's public key, 65 bytes
    std::string name;
    int64_t added = 0;      // seconds since 1970
    int64_t last_seen = 0;  // 0 = never connected since pairing
};

class KeyStore {
public:
    static constexpr size_t kMaxMacs = 16;

    /// Reads the file, or creates a fresh identity when there is none (or it can't be
    /// decrypted). False only when no key could be made at all.
    bool load();

    const crypto::PrivateKey& identity() const { return identity_; }
    std::string fingerprint() const;

    std::vector<PairedMac> macs() const;
    size_t count() const;
    bool is_paired(ByteView key) const;
    /// Adds a Mac, or renames it when the key is already listed.
    bool add(ByteView key, const std::string& name);
    bool remove(ByteView key);
    void touch(ByteView key);

private:
    bool save_locked();

    mutable std::mutex mutex_;
    crypto::PrivateKey identity_;
    std::vector<PairedMac> macs_;
    std::wstring path_;
};

}  // namespace hl
