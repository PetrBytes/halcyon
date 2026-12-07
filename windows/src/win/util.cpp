#include "util.h"

#include <shlobj.h>

#include <mutex>

namespace hl {

std::wstring widen(std::string_view utf8) {
    if (utf8.empty()) return {};
    int n = MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
    std::wstring out(static_cast<size_t>(n), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), out.data(), n);
    return out;
}

std::string narrow(std::wstring_view utf16) {
    if (utf16.empty()) return {};
    int n = WideCharToMultiByte(CP_UTF8, 0, utf16.data(), static_cast<int>(utf16.size()), nullptr, 0,
                                nullptr, nullptr);
    std::string out(static_cast<size_t>(n), '\0');
    WideCharToMultiByte(CP_UTF8, 0, utf16.data(), static_cast<int>(utf16.size()), out.data(), n, nullptr,
                        nullptr);
    return out;
}

uint64_t now_ms() { return GetTickCount64(); }

double now_seconds() {
    static const double per_tick = [] {
        LARGE_INTEGER frequency;
        QueryPerformanceFrequency(&frequency);
        return 1.0 / static_cast<double>(frequency.QuadPart);
    }();
    LARGE_INTEGER ticks;
    QueryPerformanceCounter(&ticks);
    return static_cast<double>(ticks.QuadPart) * per_tick;
}

int64_t unix_time() {
    FILETIME ft;
    GetSystemTimeAsFileTime(&ft);
    uint64_t t = (uint64_t(ft.dwHighDateTime) << 32) | ft.dwLowDateTime;
    return static_cast<int64_t>(t / 10'000'000ULL) - 11'644'473'600LL;
}

namespace {
std::wstring& data_dir_storage() {
    static std::wstring dir;
    return dir;
}
std::once_flag data_dir_once;
}  // namespace

void set_data_dir(std::wstring path) {
    data_dir_storage() = std::move(path);
    CreateDirectoryW(data_dir_storage().c_str(), nullptr);
}

const std::wstring& data_dir() {
    std::call_once(data_dir_once, [] {
        if (!data_dir_storage().empty()) return;
        PWSTR base = nullptr;
        std::wstring dir;
        if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &base)) && base) {
            dir = base;
            CoTaskMemFree(base);
        } else {
            dir = L".";
        }
        dir += L"\\HalcyonLink";
        CreateDirectoryW(dir.c_str(), nullptr);
        data_dir_storage() = dir;
    });
    return data_dir_storage();
}

bool read_file(const std::wstring& path, std::string& out, size_t max_size) {
    HANDLE f = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING,
                           FILE_ATTRIBUTE_NORMAL, nullptr);
    if (f == INVALID_HANDLE_VALUE) return false;
    LARGE_INTEGER size{};
    bool ok = GetFileSizeEx(f, &size) && size.QuadPart >= 0 && static_cast<uint64_t>(size.QuadPart) <= max_size;
    if (ok) {
        out.resize(static_cast<size_t>(size.QuadPart));
        DWORD got = 0;
        ok = out.empty() || (ReadFile(f, out.data(), static_cast<DWORD>(out.size()), &got, nullptr) &&
                             got == out.size());
    }
    CloseHandle(f);
    return ok;
}

bool write_file_atomic(const std::wstring& path, std::string_view data) {
    std::wstring temp = path + L".tmp";
    HANDLE f = CreateFileW(temp.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL,
                           nullptr);
    if (f == INVALID_HANDLE_VALUE) return false;
    DWORD wrote = 0;
    bool ok = WriteFile(f, data.data(), static_cast<DWORD>(data.size()), &wrote, nullptr) &&
              wrote == data.size() && FlushFileBuffers(f);
    CloseHandle(f);
    if (ok) ok = MoveFileExW(temp.c_str(), path.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH);
    if (!ok) DeleteFileW(temp.c_str());
    return ok;
}

std::string short_id(char prefix, std::wstring_view key) {
    // FNV-1a, 64 bit. Not a secret, just a compact name for something with a long system id.
    uint64_t h = 1469598103934665603ULL;
    for (wchar_t c : key) {
        h ^= static_cast<uint8_t>(c & 0xff);
        h *= 1099511628211ULL;
        h ^= static_cast<uint8_t>(c >> 8);
        h *= 1099511628211ULL;
    }
    static const char digits[] = "0123456789abcdef";
    std::string out(1, prefix);
    for (int shift = 60; shift >= 0; shift -= 4) out.push_back(digits[(h >> shift) & 0xf]);
    return out;
}

std::wstring computer_name() {
    wchar_t buffer[256];
    DWORD size = 256;
    if (GetComputerNameExW(ComputerNameDnsHostname, buffer, &size) && size > 0) return std::wstring(buffer, size);
    size = 256;
    if (GetComputerNameW(buffer, &size) && size > 0) return std::wstring(buffer, size);
    return L"Windows PC";
}

std::wstring exe_path() {
    std::wstring path(1024, L'\0');
    DWORD n = GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
    path.resize(n);
    return path;
}

}  // namespace hl
