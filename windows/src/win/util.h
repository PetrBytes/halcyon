// Small Windows helpers shared by the app: text conversion, time, files, a COM pointer.
#pragma once

#include <windows.h>

#include <cstdint>
#include <string>
#include <string_view>
#include <utility>

namespace hl {

std::wstring widen(std::string_view utf8);
std::string narrow(std::wstring_view utf16);

/// Milliseconds on a clock that never goes backwards.
uint64_t now_ms();
/// A precise clock for animation, in seconds from an arbitrary start.
double now_seconds();
/// Seconds since 1970.
int64_t unix_time();

/// Where the app keeps its files (%LOCALAPPDATA%\HalcyonLink), created on first use.
const std::wstring& data_dir();
/// Tests point the app somewhere else so they never touch the real keys.
void set_data_dir(std::wstring path);

bool read_file(const std::wstring& path, std::string& out, size_t max_size);
/// Writes to a temporary file and renames it over the target, so a crash can't leave half a file.
bool write_file_atomic(const std::wstring& path, std::string_view data);

/// A short, stable id safe to put on the wire: `prefix` then 16 hex digits.
std::string short_id(char prefix, std::wstring_view key);

std::wstring computer_name();
std::wstring exe_path();

/// The usual reference-counting pointer for COM interfaces.
template <typename T>
class Com {
public:
    Com() = default;
    Com(const Com& o) : p_(o.p_) {
        if (p_) p_->AddRef();
    }
    Com(Com&& o) noexcept : p_(o.p_) { o.p_ = nullptr; }
    ~Com() { reset(); }
    Com& operator=(Com o) noexcept {
        std::swap(p_, o.p_);
        return *this;
    }
    void reset() {
        if (p_) {
            p_->Release();
            p_ = nullptr;
        }
    }
    T* get() const { return p_; }
    T* operator->() const { return p_; }
    explicit operator bool() const { return p_ != nullptr; }
    T** put() {
        reset();
        return &p_;
    }
    void** put_void() {
        reset();
        return reinterpret_cast<void**>(&p_);
    }
    template <typename U>
    Com<U> as() const {
        Com<U> out;
        if (p_) p_->QueryInterface(__uuidof(U), out.put_void());
        return out;
    }

private:
    T* p_ = nullptr;
};

}  // namespace hl
