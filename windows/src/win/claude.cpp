#include "claude.h"

#include <windows.h>

#include <condition_variable>
#include <iterator>
#include <ctime>
#include <map>
#include <optional>
#include <vector>

#include "../core/claude.h"
#include "../core/json.h"
#include "util.h"

namespace hl {

namespace {

constexpr int64_t kKeepSeconds = 31 * 86400;
constexpr uint64_t kScanEvery = 10'000;     // ms between looks at the transcripts
constexpr size_t kMaxLine = 32u << 20;      // a longer line is skipped
const char kScriptName[] = "halcyon-statusline.ps1";

std::wstring env(const wchar_t* name) {
    wchar_t buffer[1024];
    DWORD n = GetEnvironmentVariableW(name, buffer, static_cast<DWORD>(std::size(buffer)));
    return n > 0 && n < std::size(buffer) ? std::wstring(buffer, n) : std::wstring();
}

std::wstring home() { return env(L"USERPROFILE"); }

/// Claude Code's own folder: %CLAUDE_CONFIG_DIR%, else %USERPROFILE%\.claude.
std::wstring claude_dir() {
    std::wstring custom = env(L"CLAUDE_CONFIG_DIR");
    if (!custom.empty()) return custom;
    std::wstring h = home();
    return h.empty() ? std::wstring() : h + L"\\.claude";
}

std::wstring settings_path() {
    std::wstring dir = claude_dir();
    return dir.empty() ? std::wstring() : dir + L"\\settings.json";
}

/// Where the status line script and what it saves live: %LOCALAPPDATA%\HalcyonLink\claude.
std::wstring status_dir() {
    std::wstring dir = data_dir() + L"\\claude";
    CreateDirectoryW(dir.c_str(), nullptr);
    return dir;
}

int64_t file_time_to_unix(const FILETIME& ft) {
    ULARGE_INTEGER v;
    v.LowPart = ft.dwLowDateTime;
    v.HighPart = ft.dwHighDateTime;
    return static_cast<int64_t>(v.QuadPart / 10'000'000ULL) - 11'644'473'600LL;
}

int local_day(int64_t t) {
    std::time_t tt = static_cast<std::time_t>(t);
    std::tm tm{};
    if (localtime_s(&tm, &tt) != 0) return 0;
    return (tm.tm_year + 1900) * 10000 + (tm.tm_mon + 1) * 100 + tm.tm_mday;
}

// ------------------------------------------------------------ settings.json, kept as it was

void dump(const json::Value& v, std::string& out, int depth) {
    auto newline = [&](int d) {
        out += '\n';
        out.append(static_cast<size_t>(d) * 2, ' ');
    };
    switch (v.type) {
    case json::Type::Null: out += "null"; break;
    case json::Type::Bool: out += v.boolean ? "true" : "false"; break;
    case json::Type::Number: out += v.string; break;  // the token exactly as it was written
    case json::Type::String: json::quote(out, v.string); break;
    case json::Type::Array:
        if (v.items.empty()) {
            out += "[]";
            break;
        }
        out += '[';
        for (size_t i = 0; i < v.items.size(); i++) {
            if (i) out += ',';
            newline(depth + 1);
            dump(v.items[i], out, depth + 1);
        }
        newline(depth);
        out += ']';
        break;
    case json::Type::Object:
        if (v.members.empty()) {
            out += "{}";
            break;
        }
        out += '{';
        for (size_t i = 0; i < v.members.size(); i++) {
            if (i) out += ',';
            newline(depth + 1);
            json::quote(out, v.members[i].first);
            out += ": ";
            dump(v.members[i].second, out, depth + 1);
        }
        newline(depth);
        out += '}';
        break;
    }
}

json::Value* member(json::Value& object, std::string_view key) {
    for (auto& [k, v] : object.members)
        if (k == key) return &v;
    return nullptr;
}

json::Value string_value(std::string text) {
    json::Value v;
    v.type = json::Type::String;
    v.string = std::move(text);
    return v;
}

/// Reads settings.json. A missing file is an empty object; one that isn't JSON is an error,
/// because writing it back would lose what the person wrote.
bool read_settings(json::Value& out, std::string& error) {
    out = json::Value();
    out.type = json::Type::Object;
    std::wstring path = settings_path();
    if (path.empty()) {
        error = "Halcyon Link couldn't find your user folder.";
        return false;
    }
    if (GetFileAttributesW(path.c_str()) == INVALID_FILE_ATTRIBUTES) return true;
    std::string text;
    if (!read_file(path, text, 4u << 20)) {
        error = "Claude Code's settings.json couldn't be read, so it was left unchanged.";
        return false;
    }
    if (text.find_first_not_of(" \t\r\n") == std::string::npos) return true;
    if (text.size() >= 3 && static_cast<unsigned char>(text[0]) == 0xEF) text.erase(0, 3);  // a UTF-8 BOM
    if (!json::parse(text, out, {64, 1'000'000})) {
        error = "Claude Code's settings.json isn't plain JSON (comments or a typo?), so it was left unchanged.";
        return false;
    }
    return true;
}

bool write_settings(const json::Value& settings, std::string& error) {
    std::wstring path = settings_path();
    CreateDirectoryW(claude_dir().c_str(), nullptr);
    std::wstring backup = path + L".halcyon-backup";
    if (GetFileAttributesW(path.c_str()) != INVALID_FILE_ATTRIBUTES &&
        GetFileAttributesW(backup.c_str()) == INVALID_FILE_ATTRIBUTES)
        CopyFileW(path.c_str(), backup.c_str(), TRUE);
    std::string text;
    dump(settings, text, 0);
    text += '\n';
    if (!write_file_atomic(path, text)) {
        error = "Claude Code's settings.json couldn't be saved.";
        return false;
    }
    return true;
}

const char kScript[] =
    "# Added by Halcyon Link so your Mac's Claude widget can show this PC's plan limits.\r\n"
    "# It saves what Claude Code passes to its status line, then runs the status line you had\r\n"
    "# before, if any. Turn it off in Halcyon Link > Settings > Claude Code.\r\n"
    "$ErrorActionPreference = 'SilentlyContinue'\r\n"
    "$data = [Console]::In.ReadToEnd()\r\n"
    "$tmp = Join-Path $PSScriptRoot ('.latest.' + $PID)\r\n"
    "[IO.File]::WriteAllText($tmp, $data)\r\n"
    "Move-Item -LiteralPath $tmp -Destination (Join-Path $PSScriptRoot 'latest.json') -Force\r\n"
    "$prev = Join-Path $PSScriptRoot 'previous-command'\r\n"
    "if (Test-Path -LiteralPath $prev) {\r\n"
    "  $cmd = ([IO.File]::ReadAllText($prev)).Trim()\r\n"
    "  if ($cmd) {\r\n"
    "    # Claude Code runs status lines with Git Bash when it is installed, else PowerShell.\r\n"
    "    $bash = $env:CLAUDE_CODE_GIT_BASH_PATH\r\n"
    "    if (-not $bash) {\r\n"
    "      $git = (Get-Command git -ErrorAction SilentlyContinue).Source\r\n"
    "      if ($git) { $b = Join-Path (Split-Path (Split-Path $git)) 'bin\\bash.exe'; if (Test-Path $b) { $bash = $b } }\r\n"
    "    }\r\n"
    "    if ($bash) { $data | & $bash -c $cmd } else { $data | powershell -NoProfile -Command $cmd }\r\n"
    "  }\r\n"
    "}\r\n";

std::string forward_slashes(std::string path) {
    for (char& c : path)
        if (c == '\\') c = '/';
    return path;
}

}  // namespace

// ---------------------------------------------------------------- the engine

struct ClaudeEngine::Impl {
    struct FileState {
        uint64_t offset = 0;
    };

    claude::Ledger ledger{0};
    std::map<std::wstring, FileState> files;
    std::optional<claude::Limits> limits;
    int64_t status_stamp = 0;
    std::mutex wait_mutex;
    std::condition_variable wake;
    bool woken = false;

    void scan() {
        const int64_t now = unix_time();
        ledger.prune(now - kKeepSeconds);
        std::wstring root = claude_dir();
        if (!root.empty()) walk(root + L"\\projects", 0, now - kKeepSeconds);
        read_status();
    }

    void walk(const std::wstring& dir, int depth, int64_t since) {
        WIN32_FIND_DATAW found;
        HANDLE h = FindFirstFileExW((dir + L"\\*").c_str(), FindExInfoBasic, &found, FindExSearchNameMatch, nullptr,
                                    FIND_FIRST_EX_LARGE_FETCH);
        if (h == INVALID_HANDLE_VALUE) return;
        do {
            std::wstring name = found.cFileName;
            if (name == L"." || name == L"..") continue;
            if (found.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) continue;  // no links out of the folder
            std::wstring path = dir + L"\\" + name;
            if (found.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
                if (depth < 3) walk(path, depth + 1, since);
                continue;
            }
            if (name.size() < 7 || name.compare(name.size() - 6, 6, L".jsonl") != 0) continue;
            if (file_time_to_unix(found.ftLastWriteTime) < since) continue;
            uint64_t size = (static_cast<uint64_t>(found.nFileSizeHigh) << 32) | found.nFileSizeLow;
            ingest(path, name.substr(0, name.size() - 6), size);
        } while (FindNextFileW(h, &found));
        FindClose(h);
    }

    void ingest(const std::wstring& path, const std::wstring& stem, uint64_t size) {
        FileState& state = files[path];
        if (size < state.offset) state.offset = 0;  // rewritten: read it again
        if (size == state.offset) return;
        HANDLE f = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                               nullptr, OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, nullptr);
        if (f == INVALID_HANDLE_VALUE) return;
        LARGE_INTEGER at;
        at.QuadPart = static_cast<LONGLONG>(state.offset);
        if (!SetFilePointerEx(f, at, nullptr, FILE_BEGIN)) {
            CloseHandle(f);
            return;
        }
        const std::string session = narrow(stem);
        std::string carry, chunk(1u << 20, '\0');
        uint64_t consumed = state.offset;
        DWORD got = 0;
        while (ReadFile(f, chunk.data(), static_cast<DWORD>(chunk.size()), &got, nullptr) && got > 0) {
            carry.append(chunk.data(), got);
            consumed += got;
            size_t start = 0;
            for (size_t nl = carry.find('\n'); nl != std::string::npos; nl = carry.find('\n', start)) {
                if (nl > start) ledger.ingest_line(std::string_view(carry).substr(start, nl - start), session);
                start = nl + 1;
            }
            carry.erase(0, start);
            if (carry.size() > kMaxLine) {
                // A runaway line: skip past it.
                state.offset = consumed;
                carry.clear();
            }
        }
        CloseHandle(f);
        state.offset = consumed - carry.size();  // an unfinished last line is read next time
    }

    void read_status() {
        std::wstring path = status_dir() + L"\\latest.json";
        WIN32_FILE_ATTRIBUTE_DATA attrs;
        if (!GetFileAttributesExW(path.c_str(), GetFileExInfoStandard, &attrs)) return;
        int64_t stamp = file_time_to_unix(attrs.ftLastWriteTime);
        if (stamp == status_stamp) return;
        std::string text;
        if (!read_file(path, text, 256 * 1024)) return;
        status_stamp = stamp;
        if (auto l = claude::parse_status(text, stamp)) limits = l;
    }
};

ClaudeEngine::ClaudeEngine() : impl_(std::make_unique<Impl>()) {}

ClaudeEngine::~ClaudeEngine() { stop(); }

void ClaudeEngine::start(std::function<void()> on_change) {
    on_change_ = std::move(on_change);
    stopping_ = false;
    thread_ = std::thread([this] { run(); });
}

void ClaudeEngine::stop() {
    if (!thread_.joinable()) return;
    stopping_ = true;
    {
        std::lock_guard lock(impl_->wait_mutex);
        impl_->woken = true;
    }
    impl_->wake.notify_all();
    thread_.join();
}

void ClaudeEngine::set_demand(bool on) {
    if (demand_.exchange(on) == on) return;
    {
        std::lock_guard lock(impl_->wait_mutex);
        impl_->woken = true;
    }
    impl_->wake.notify_all();
}

void ClaudeEngine::set_sharing(bool on) {
    if (sharing_.exchange(on) == on) return;
    {
        std::lock_guard lock(impl_->wait_mutex);
        impl_->woken = true;
    }
    impl_->wake.notify_all();
}

uint64_t ClaudeEngine::message(uint64_t seen, std::string& out) {
    std::lock_guard lock(mutex_);
    if (revision_ == 0 || revision_ == seen) return seen;
    out = text_;
    return revision_;
}

void ClaudeEngine::publish(std::string text) {
    {
        std::lock_guard lock(mutex_);
        if (text == text_) return;
        text_ = std::move(text);
        revision_++;
    }
    if (on_change_) on_change_();
}

void ClaudeEngine::run() {
    SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_LOWEST);
    while (!stopping_) {
        if (!demand_) {
            std::unique_lock lock(impl_->wait_mutex);
            impl_->wake.wait(lock, [&] { return impl_->woken; });
            impl_->woken = false;
            continue;
        }
        if (!sharing_) {
            publish(R"({"t":"claude","shared":false})");
        } else {
            impl_->scan();
            publish(impl_->ledger.message(unix_time(), local_day, impl_->limits, hook_installed()));
        }
        std::unique_lock lock(impl_->wait_mutex);
        impl_->wake.wait_for(lock, std::chrono::milliseconds(kScanEvery), [&] { return impl_->woken; });
        impl_->woken = false;
    }
}

// ---------------------------------------------------------------- the status line

bool ClaudeEngine::hook_installed() {
    std::wstring path = settings_path();
    std::string text;
    if (path.empty() || !read_file(path, text, 4u << 20)) return false;
    return text.find(kScriptName) != std::string::npos;
}

bool ClaudeEngine::install_hook(std::string& error) {
    json::Value settings;
    if (!read_settings(settings, error)) return false;
    std::wstring dir = status_dir();
    std::wstring script = dir + L"\\" + widen(kScriptName);
    if (!write_file_atomic(script, kScript)) {
        error = "The status line script couldn't be saved.";
        return false;
    }
    json::Value* line = member(settings, "statusLine");
    if (line && line->is_object()) {
        const std::string* old = line->string_at("command");
        if (old && old->find(kScriptName) == std::string::npos) {
            // Keep the person's own status line running, and restorable.
            write_file_atomic(dir + L"\\previous-command", *old);
            std::string saved;
            dump(*line, saved, 0);
            write_file_atomic(dir + L"\\previous-statusline.json", saved);
        }
    } else {
        if (line) *line = json::Value();
        else settings.members.emplace_back("statusLine", json::Value());
        line = member(settings, "statusLine");
        line->type = json::Type::Object;
    }
    // Forward slashes: Git Bash would eat backslashes, and PowerShell takes either.
    std::string command = "powershell -NoProfile -ExecutionPolicy Bypass -File \"" +
                          forward_slashes(narrow(script)) + "\"";
    if (json::Value* type = member(*line, "type")) *type = string_value("command");
    else line->members.emplace_back("type", string_value("command"));
    if (json::Value* cmd = member(*line, "command")) *cmd = string_value(command);
    else line->members.emplace_back("command", string_value(command));
    return write_settings(settings, error);
}

bool ClaudeEngine::uninstall_hook(std::string& error) {
    json::Value settings;
    if (!read_settings(settings, error)) return false;
    std::wstring dir = status_dir();
    json::Value* line = member(settings, "statusLine");
    const std::string* cmd = line && line->is_object() ? line->string_at("command") : nullptr;
    if (cmd && cmd->find(kScriptName) != std::string::npos) {
        std::string saved;
        json::Value previous;
        if (read_file(dir + L"\\previous-statusline.json", saved, 64 * 1024) && json::parse(saved, previous, {16, 4096}) &&
            !previous.members.empty()) {
            *line = previous;
        } else {
            std::erase_if(settings.members, [](const auto& m) { return m.first == "statusLine"; });
        }
        if (!write_settings(settings, error)) return false;
    }
    for (const wchar_t* name : {L"previous-command", L"previous-statusline.json", L"halcyon-statusline.ps1"})
        DeleteFileW((dir + L"\\" + name).c_str());
    return true;
}

}  // namespace hl
