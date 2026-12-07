#include "keystore.h"

#include <windows.h>

#include <dpapi.h>

#include <algorithm>

#include "../core/json.h"
#include "../core/proto.h"
#include "util.h"

namespace hl {

namespace {

constexpr char kEntropy[] = "HalcyonLink keystore v1";
constexpr size_t kMaxFile = 256 * 1024;

bool protect(std::string_view plain, std::string& sealed) {
    DATA_BLOB in{static_cast<DWORD>(plain.size()), reinterpret_cast<BYTE*>(const_cast<char*>(plain.data()))};
    DATA_BLOB entropy{sizeof kEntropy - 1, reinterpret_cast<BYTE*>(const_cast<char*>(kEntropy))};
    DATA_BLOB out{};
    if (!CryptProtectData(&in, L"Halcyon Link keys", &entropy, nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &out))
        return false;
    sealed.assign(reinterpret_cast<char*>(out.pbData), out.cbData);
    LocalFree(out.pbData);
    return true;
}

bool unprotect(std::string_view sealed, std::string& plain) {
    DATA_BLOB in{static_cast<DWORD>(sealed.size()), reinterpret_cast<BYTE*>(const_cast<char*>(sealed.data()))};
    DATA_BLOB entropy{sizeof kEntropy - 1, reinterpret_cast<BYTE*>(const_cast<char*>(kEntropy))};
    DATA_BLOB out{};
    if (!CryptUnprotectData(&in, nullptr, &entropy, nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &out))
        return false;
    plain.assign(reinterpret_cast<char*>(out.pbData), out.cbData);
    SecureZeroMemory(out.pbData, out.cbData);
    LocalFree(out.pbData);
    return true;
}

}  // namespace

bool KeyStore::load() {
    std::lock_guard lock(mutex_);
    path_ = data_dir() + L"\\keys.bin";
    macs_.clear();

    std::string sealed, plain;
    bool have_file = read_file(path_, sealed, kMaxFile);
    if (have_file && unprotect(sealed, plain)) {
        json::Value root;
        if (json::parse(plain, root, {6, 512})) {
            const std::string* pub = root.string_at("pub");
            const std::string* key = root.string_at("key");
            Bytes pub_bytes, scalar;
            if (pub && key && base64_decode(*pub, pub_bytes, crypto::kPublicKeySize) &&
                base64_decode(*key, scalar, crypto::kScalarSize)) {
                if (auto imported = crypto::PrivateKey::import(pub_bytes, scalar)) identity_ = std::move(*imported);
            }
            secure_zero(scalar.data(), scalar.size());
            if (const json::Value* list = root.find("macs"); list && list->is_array() && identity_.valid()) {
                for (const json::Value& item : list->items) {
                    if (macs_.size() >= kMaxMacs) break;
                    const std::string* mac_key = item.string_at("key");
                    PairedMac mac;
                    if (!mac_key || !base64_decode(*mac_key, mac.key, crypto::kPublicKeySize)) continue;
                    if (!crypto::valid_public_key(mac.key)) continue;
                    const std::string* name = item.string_at("name");
                    mac.name = proto::clean_name(name ? std::string_view(*name) : std::string_view(), "Mac");
                    mac.added = static_cast<int64_t>(item.number_at("added").value_or(0));
                    mac.last_seen = static_cast<int64_t>(item.number_at("seen").value_or(0));
                    macs_.push_back(std::move(mac));
                }
            }
        }
        secure_zero(plain.data(), plain.size());
    }
    if (identity_.valid()) return true;

    // No usable file. Keep an unreadable one aside rather than silently destroying it,
    // then start over: without the old key every earlier pairing is void anyway.
    if (have_file) MoveFileExW(path_.c_str(), (path_ + L".unreadable").c_str(), MOVEFILE_REPLACE_EXISTING);
    macs_.clear();
    auto fresh = crypto::PrivateKey::generate();
    if (!fresh) return false;
    identity_ = std::move(*fresh);
    return save_locked();
}

bool KeyStore::save_locked() {
    Bytes scalar = identity_.export_scalar();
    json::Writer w;
    w.begin_object();
    w.field("v", 1);
    w.field("pub", base64_encode(identity_.public_key()));
    w.field("key", base64_encode(scalar));
    w.key("macs").begin_array();
    for (const PairedMac& mac : macs_) {
        w.begin_object();
        w.field("key", base64_encode(mac.key));
        w.field("name", mac.name);
        w.field("added", mac.added);
        w.field("seen", mac.last_seen);
        w.end_object();
    }
    w.end_array();
    w.end_object();
    secure_zero(scalar.data(), scalar.size());

    std::string plain = w.take(), sealed;
    bool ok = protect(plain, sealed) && write_file_atomic(path_, sealed);
    secure_zero(plain.data(), plain.size());
    return ok;
}

std::string KeyStore::fingerprint() const { return proto::fingerprint(identity_.public_key()); }

std::vector<PairedMac> KeyStore::macs() const {
    std::lock_guard lock(mutex_);
    return macs_;
}

size_t KeyStore::count() const {
    std::lock_guard lock(mutex_);
    return macs_.size();
}

bool KeyStore::is_paired(ByteView key) const {
    std::lock_guard lock(mutex_);
    bool found = false;
    for (const PairedMac& mac : macs_) found |= ct_equal(mac.key, key);
    return found;
}

bool KeyStore::add(ByteView key, const std::string& name) {
    std::lock_guard lock(mutex_);
    int64_t now = unix_time();
    auto it = std::find_if(macs_.begin(), macs_.end(), [&](const PairedMac& m) { return ct_equal(m.key, key); });
    if (it != macs_.end()) {
        it->name = name;
        it->added = now;
    } else {
        if (macs_.size() >= kMaxMacs) return false;
        macs_.push_back({Bytes(key.begin(), key.end()), name, now, 0});
    }
    return save_locked();
}

bool KeyStore::remove(ByteView key) {
    std::lock_guard lock(mutex_);
    size_t before = macs_.size();
    std::erase_if(macs_, [&](const PairedMac& m) { return ct_equal(m.key, key); });
    return macs_.size() != before && save_locked();
}

void KeyStore::touch(ByteView key) {
    std::lock_guard lock(mutex_);
    for (PairedMac& mac : macs_) {
        if (ct_equal(mac.key, key)) {
            mac.last_seen = unix_time();
            save_locked();
            return;
        }
    }
}

}  // namespace hl
