#include <windows.h>

#include <evntcons.h>
#include <evntrace.h>
#include <shellapi.h>

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cwctype>
#include <deque>
#include <unordered_map>
#include <vector>

#include "game.h"
#include "util.h"

namespace hl {

namespace {

constexpr wchar_t kSessionName[] = L"HalcyonLink-Frames";

// The providers PresentMon reads. Event ids are from their manifests.
constexpr GUID kDxgi = {0xCA11C036, 0x0102, 0x4A2D, {0xA6, 0xAD, 0xF0, 0x3C, 0xFE, 0xD5, 0xD3, 0xC9}};
constexpr GUID kD3D9 = {0x783ACA0A, 0x790E, 0x4D7F, {0x84, 0x51, 0xAA, 0x85, 0x05, 0x11, 0xC6, 0xB9}};
constexpr GUID kDxgKrnl = {0x802EC45A, 0x1E99, 0x4B83, {0x99, 0x20, 0x87, 0xC9, 0x82, 0x77, 0xBA, 0x9D}};
constexpr USHORT kDxgiPresent = 42, kDxgiPresentMpo = 55;  // Present_Start, PresentMultiplaneOverlay_Start
constexpr USHORT kD3D9Present = 1;                          // Present_Start
constexpr USHORT kKrnlBlit = 166, kKrnlFlip = 168, kKrnlPresent = 184, kKrnlFlipMpo = 252;
constexpr ULONGLONG kKrnlKeywords = 0x1ULL | 0x8000000000000000ULL;  // Base | Performance

// EVENT_FILTER_EVENT_ID, which older SDK headers lack.
constexpr ULONG kFilterEventId = 0x80000200;
struct EventIdFilter {
    BOOLEAN filter_in;
    UCHAR reserved;
    USHORT count;
    USHORT events[4];
};

enum Source { Dxgi, D3D9, Kernel, kSources };

constexpr int kWindowSeconds = 60;
constexpr size_t kMaxPending = 4096;  // frame times kept per program between two looks

/// Programs that present all the time but are never the game: the shell, browsers, chat.
bool never_a_game(std::wstring exe) {
    for (wchar_t& c : exe) c = static_cast<wchar_t>(std::towlower(c));
    static const wchar_t* const names[] = {
        L"explorer.exe", L"dwm.exe", L"chrome.exe", L"msedge.exe", L"firefox.exe", L"opera.exe", L"brave.exe",
        L"vivaldi.exe", L"arc.exe", L"discord.exe", L"code.exe", L"devenv.exe", L"halconlink.exe",
        L"halcyonlink.exe", L"steamwebhelper.exe", L"searchhost.exe", L"startmenuexperiencehost.exe",
        L"shellexperiencehost.exe", L"textinputhost.exe", L"applicationframehost.exe", L"windowsterminal.exe",
        L"slack.exe", L"spotify.exe", L"ms-teams.exe", L"teams.exe", L"obs64.exe", L"lockapp.exe",
        L"msedgewebview2.exe", L"widgets.exe", L"notepad.exe", L"photos.exe", L"systemsettings.exe",
        L"taskmgr.exe", L"missioncenter.exe", L"idea64.exe", L"studio64.exe", L"zoom.exe"};
    for (const wchar_t* n : names)
        if (exe == n) return true;
    return false;
}

std::wstring file_name(const std::wstring& path) {
    size_t slash = path.find_last_of(L"\\/");
    return slash == std::wstring::npos ? path : path.substr(slash + 1);
}

/// The product name in the executable's version resource, without trademark signs.
std::wstring product_name(const std::wstring& path) {
    DWORD ignored = 0, size = GetFileVersionInfoSizeW(path.c_str(), &ignored);
    if (size == 0 || size > 4 * 1024 * 1024) return {};
    std::vector<uint8_t> data(size);
    if (!GetFileVersionInfoW(path.c_str(), 0, size, data.data())) return {};
    struct Translation {
        WORD language, codepage;
    };
    Translation* t = nullptr;
    UINT bytes = 0;
    if (!VerQueryValueW(data.data(), L"\\VarFileInfo\\Translation", reinterpret_cast<void**>(&t), &bytes) || !t ||
        bytes < sizeof(Translation))
        return {};
    for (const wchar_t* field : {L"ProductName", L"FileDescription"}) {
        wchar_t query[96];
        swprintf(query, 96, L"\\StringFileInfo\\%04x%04x\\%ls", t->language, t->codepage, field);
        wchar_t* value = nullptr;
        UINT chars = 0;
        if (!VerQueryValueW(data.data(), query, reinterpret_cast<void**>(&value), &chars) || !value || chars == 0)
            continue;
        std::wstring text(value);
        std::wstring clean;
        for (wchar_t c : text)
            if (c != L'™' && c != L'®' && c != L'©') clean += c;
        while (!clean.empty() && std::iswspace(clean.back())) clean.pop_back();
        // Engine and runtime names say nothing about the game.
        std::wstring low = clean;
        for (wchar_t& c : low) c = static_cast<wchar_t>(std::towlower(c));
        if (clean.empty() || clean.size() > 60 || low.find(L"java") != std::wstring::npos ||
            low.find(L"windows") != std::wstring::npos || low.find(L"bootstrap") != std::wstring::npos ||
            low.find(L"unreal") != std::wstring::npos || low.find(L"unity") != std::wstring::npos)
            continue;
        return clean;
    }
    return {};
}

struct ProcessFacts {
    std::wstring exe, name;
    int64_t started = 0;
};

ProcessFacts process_facts(uint32_t pid, HWND window) {
    ProcessFacts f;
    HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (!process) return f;
    wchar_t path[MAX_PATH * 2];
    DWORD chars = MAX_PATH * 2;
    if (QueryFullProcessImageNameW(process, 0, path, &chars)) {
        f.exe = file_name(path);
        f.name = product_name(path);
    }
    FILETIME created{}, exited{}, kernel{}, user{};
    if (GetProcessTimes(process, &created, &exited, &kernel, &user)) {
        ULARGE_INTEGER t{};
        t.LowPart = created.dwLowDateTime;
        t.HighPart = created.dwHighDateTime;
        if (t.QuadPart > 116444736000000000ULL) f.started = static_cast<int64_t>((t.QuadPart - 116444736000000000ULL) / 10000000ULL);
    }
    CloseHandle(process);
    // Minecraft runs in Java, whose version resource only says "Java". Its window class gives it away.
    std::wstring low = f.exe;
    for (wchar_t& c : low) c = static_cast<wchar_t>(std::towlower(c));
    if (low == L"javaw.exe" || low == L"java.exe") {
        wchar_t cls[64] = {};
        GetClassNameW(window, cls, 64);
        f.name = std::wstring(cls).rfind(L"GLFW", 0) == 0 ? L"Minecraft" : L"Java game";
    }
    if (f.name.empty() && !f.exe.empty()) {
        f.name = f.exe;
        if (f.name.size() > 4 && _wcsicmp(f.name.c_str() + f.name.size() - 4, L".exe") == 0) f.name.resize(f.name.size() - 4);
    }
    return f;
}

double percentile(std::vector<float>& v, double p) {
    if (v.empty()) return 0;
    size_t k = std::min(v.size() - 1, static_cast<size_t>(std::floor(p * static_cast<double>(v.size() - 1))));
    std::nth_element(v.begin(), v.begin() + static_cast<ptrdiff_t>(k), v.end());
    return v[k];
}

}  // namespace

struct GameEngine::Impl {
    HANDLE wake = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    double ticks_per_ms = 0;

    // Written by the trace thread, read once a second.
    struct Track {
        int64_t last = 0;
        std::vector<float> pending;
    };
    struct Program {
        Track sources[kSources];
        int64_t seen = 0;
    };
    std::mutex frames_mutex;
    std::unordered_map<uint32_t, Program> programs;

    // The trace session.
    TRACEHANDLE session = 0, consumer = INVALID_PROCESSTRACE_HANDLE;
    std::vector<uint8_t> properties;
    std::thread consumer_thread;

    // The game being watched.
    uint32_t game_pid = 0;
    int game_source = Dxgi;
    ProcessFacts facts;
    std::deque<std::vector<float>> window;  // frame times (ms), one entry per second
    uint64_t game_frames = 0;
    double sum_fps = 0;
    int quiet_seconds = 0;
    uint32_t candidate = 0;
    int candidate_seconds = 0;
    GameSnapshot::Last last;
    double low1_cache = 0;
    uint64_t revision = 0;

    Impl() {
        LARGE_INTEGER f{};
        QueryPerformanceFrequency(&f);
        ticks_per_ms = static_cast<double>(f.QuadPart) / 1000.0;
    }
    ~Impl() {
        close();
        CloseHandle(wake);
    }

    EVENT_TRACE_PROPERTIES* props() {
        size_t name_bytes = sizeof kSessionName;
        properties.assign(sizeof(EVENT_TRACE_PROPERTIES) + name_bytes + 16, 0);
        auto* p = reinterpret_cast<EVENT_TRACE_PROPERTIES*>(properties.data());
        p->Wnode.BufferSize = static_cast<ULONG>(properties.size());
        p->Wnode.Flags = WNODE_FLAG_TRACED_GUID;
        p->Wnode.ClientContext = 1;  // QueryPerformanceCounter timestamps
        p->LogFileMode = EVENT_TRACE_REAL_TIME_MODE;
        p->BufferSize = 16;  // KB
        p->MinimumBuffers = 4;
        p->MaximumBuffers = 16;
        p->FlushTimer = 1;   // seconds
        p->LoggerNameOffset = sizeof(EVENT_TRACE_PROPERTIES);
        return p;
    }

    static void WINAPI on_event(PEVENT_RECORD e) {
        auto* self = static_cast<Impl*>(e->UserContext);
        const GUID& g = e->EventHeader.ProviderId;
        USHORT id = e->EventHeader.EventDescriptor.Id;
        int source;
        if (IsEqualGUID(g, kDxgi)) {
            if (id != kDxgiPresent && id != kDxgiPresentMpo) return;
            source = Dxgi;
        } else if (IsEqualGUID(g, kD3D9)) {
            if (id != kD3D9Present) return;
            source = D3D9;
        } else if (IsEqualGUID(g, kDxgKrnl)) {
            if (id != kKrnlBlit && id != kKrnlFlip && id != kKrnlPresent && id != kKrnlFlipMpo) return;
            source = Kernel;
        } else {
            return;
        }
        uint32_t pid = e->EventHeader.ProcessId;
        if (pid == 0 || pid == 4) return;
        int64_t ts = e->EventHeader.TimeStamp.QuadPart;
        std::lock_guard lock(self->frames_mutex);
        Program& p = self->programs[pid];
        Track& t = p.sources[source];
        if (t.last && ts > t.last) {
            double ms = static_cast<double>(ts - t.last) / self->ticks_per_ms;
            if (ms > 0.05 && ms < 5000 && t.pending.size() < kMaxPending) t.pending.push_back(static_cast<float>(ms));
        }
        t.last = ts;
        p.seen = ts;
    }

    static ULONG enable(TRACEHANDLE session, const GUID& provider, ULONGLONG keywords, const USHORT* ids, USHORT count) {
        EventIdFilter filter{};
        filter.filter_in = TRUE;
        filter.count = count;
        for (USHORT i = 0; i < count && i < 4; i++) filter.events[i] = ids[i];
        EVENT_FILTER_DESCRIPTOR desc{};
        desc.Ptr = reinterpret_cast<ULONGLONG>(&filter);
        desc.Size = static_cast<ULONG>(offsetof(EventIdFilter, events) + count * sizeof(USHORT));
        desc.Type = kFilterEventId;
        ENABLE_TRACE_PARAMETERS params{};
        params.Version = ENABLE_TRACE_PARAMETERS_VERSION_2;
        params.EnableFilterDesc = &desc;
        params.FilterDescCount = 1;
        ULONG rc = EnableTraceEx2(session, &provider, EVENT_CONTROL_CODE_ENABLE_PROVIDER, TRACE_LEVEL_INFORMATION,
                                  keywords, 0, 0, &params);
        // Event id filters arrived in Windows 8.1; the callback filters too.
        if (rc != ERROR_SUCCESS)
            rc = EnableTraceEx2(session, &provider, EVENT_CONTROL_CODE_ENABLE_PROVIDER, TRACE_LEVEL_INFORMATION,
                                keywords, 0, 0, nullptr);
        return rc;
    }

    /// Starts the trace session. Returns the state to report.
    GameSnapshot::State open() {
        if (session) return GameSnapshot::State::Idle;
        // A session left behind by a crash would block ours.
        ControlTraceW(0, kSessionName, props(), EVENT_TRACE_CONTROL_STOP);
        ULONG rc = StartTraceW(&session, kSessionName, props());
        if (rc != ERROR_SUCCESS) {
            session = 0;
            return rc == ERROR_ACCESS_DENIED ? GameSnapshot::State::Denied : GameSnapshot::State::Failed;
        }
        const USHORT dxgi[] = {kDxgiPresent, kDxgiPresentMpo};
        const USHORT d3d9[] = {kD3D9Present};
        const USHORT krnl[] = {kKrnlBlit, kKrnlFlip, kKrnlPresent, kKrnlFlipMpo};
        ULONG a = enable(session, kDxgi, ~0ULL, dxgi, 2);
        enable(session, kD3D9, ~0ULL, d3d9, 1);
        enable(session, kDxgKrnl, kKrnlKeywords, krnl, 4);
        if (a == ERROR_ACCESS_DENIED) {
            close();
            return GameSnapshot::State::Denied;
        }

        EVENT_TRACE_LOGFILEW log{};
        log.LoggerName = const_cast<wchar_t*>(kSessionName);
        log.ProcessTraceMode = PROCESS_TRACE_MODE_REAL_TIME | PROCESS_TRACE_MODE_EVENT_RECORD;
        log.EventRecordCallback = &Impl::on_event;
        log.Context = this;
        consumer = OpenTraceW(&log);
        if (consumer == INVALID_PROCESSTRACE_HANDLE) {
            DWORD err = GetLastError();
            close();
            return err == ERROR_ACCESS_DENIED ? GameSnapshot::State::Denied : GameSnapshot::State::Failed;
        }
        TRACEHANDLE handle = consumer;
        consumer_thread = std::thread([handle] {
            SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_BELOW_NORMAL);
            TRACEHANDLE h = handle;
            ProcessTrace(&h, 1, nullptr, nullptr);
        });
        return GameSnapshot::State::Idle;
    }

    void close() {
        if (session) {
            ControlTraceW(session, nullptr, props(), EVENT_TRACE_CONTROL_STOP);
            session = 0;
        }
        if (consumer != INVALID_PROCESSTRACE_HANDLE) {
            CloseTrace(consumer);
            consumer = INVALID_PROCESSTRACE_HANDLE;
        }
        if (consumer_thread.joinable()) consumer_thread.join();
        std::lock_guard lock(frames_mutex);
        programs.clear();
        reset_game();
    }

    void reset_game() {
        if (game_pid && game_frames > 0 && !facts.name.empty()) {
            last.name = narrow(facts.name);
            last.started = facts.started;
            last.ended = unix_time();
            last.avg = sum_fps;
            last.low1 = low1_cache;
        }
        game_pid = 0;
        facts = {};
        window.clear();
        game_frames = 0;
        sum_fps = 0;
        quiet_seconds = 0;
        low1_cache = 0;
    }

    /// Once a second: what the game in front did since the last look.
    std::shared_ptr<GameSnapshot> tick() {
        // Take this second's frame times out from under the trace thread.
        std::unordered_map<uint32_t, std::vector<float>> frames;
        std::unordered_map<uint32_t, int> source_of;
        {
            std::lock_guard lock(frames_mutex);
            LARGE_INTEGER now{};
            QueryPerformanceCounter(&now);
            for (auto it = programs.begin(); it != programs.end();) {
                Program& p = it->second;
                // The richest source wins: DXGI and Direct3D 9 see the game's own presents,
                // the kernel's events catch Vulkan and OpenGL.
                for (int s = 0; s < kSources; s++) {
                    if (p.sources[s].pending.empty()) continue;
                    if (!frames.count(it->first)) {
                        frames[it->first].swap(p.sources[s].pending);
                        source_of[it->first] = s;
                    }
                    p.sources[s].pending.clear();
                }
                if (static_cast<double>(now.QuadPart - p.seen) / ticks_per_ms > 10'000) it = programs.erase(it);
                else ++it;
            }
        }

        HWND front = GetForegroundWindow();
        DWORD front_pid = 0;
        if (front) GetWindowThreadProcessId(front, &front_pid);

        auto s = std::make_shared<GameSnapshot>();
        s->revision = ++revision;

        // A program becomes the game after presenting in front for three seconds running.
        auto it = frames.find(front_pid);
        bool front_presents = front_pid && front_pid != game_pid && it != frames.end() && it->second.size() >= 15;
        if (front_presents) {
            if (candidate != front_pid) {
                candidate = front_pid;
                candidate_seconds = 0;
            }
            if (++candidate_seconds >= 3) {
                ProcessFacts f = process_facts(front_pid, front);
                if (!f.exe.empty() && !never_a_game(f.exe)) {
                    reset_game();
                    game_pid = front_pid;
                    facts = std::move(f);
                }
                candidate = 0;
            }
        } else if (front_pid != candidate) {
            candidate = 0;
        }

        if (game_pid) {
            auto mine = frames.find(game_pid);
            std::vector<float> now = mine != frames.end() ? std::move(mine->second) : std::vector<float>();
            if (mine != frames.end()) game_source = source_of[game_pid];
            quiet_seconds = now.size() < 2 ? quiet_seconds + 1 : 0;
            // Gone for five seconds (closed, or minimised and not drawing): the session ended.
            if (quiet_seconds >= 5) {
                reset_game();
            } else {
                game_frames += now.size();
                window.push_back(std::move(now));
                while (window.size() > kWindowSeconds) window.pop_front();
            }
        }

        if (!game_pid) {
            s->state = GameSnapshot::State::Idle;
            s->last = last;
            return s;
        }

        const std::vector<float>& second = window.back();
        double sum = 0, longest = 0;
        for (float f : second) {
            sum += f;
            longest = std::max<double>(longest, f);
        }
        std::vector<float> all;
        size_t total = 0;
        for (const auto& v : window) total += v.size();
        all.reserve(total);
        double all_ms = 0;
        for (const auto& v : window)
            for (float f : v) {
                all.push_back(f);
                all_ms += f;
            }

        s->state = GameSnapshot::State::Playing;
        s->pid = game_pid;
        s->name = narrow(facts.name);
        s->exe = narrow(facts.exe);
        s->started = facts.started;
        s->api = game_source == Dxgi ? "DXGI" : game_source == D3D9 ? "DirectX 9" : "Other";
        s->fps = sum > 0 ? static_cast<double>(second.size()) * 1000.0 / sum : 0;
        s->frame_ms = second.empty() ? 0 : sum / static_cast<double>(second.size());
        s->frame_max = longest;
        s->avg = all_ms > 0 ? static_cast<double>(all.size()) * 1000.0 / all_ms : 0;
        s->frames = game_frames;
        if (!all.empty()) {
            double median = percentile(all, 0.5);
            double threshold = std::max(2 * median, 25.0);
            int stutters = 0;
            for (float f : all)
                if (f > threshold) stutters++;
            s->stutters = stutters;
            double p99 = percentile(all, 0.99), p999 = percentile(all, 0.999);
            s->low1 = p99 > 0 ? 1000.0 / p99 : 0;
            s->low01 = p999 > 0 ? 1000.0 / p999 : 0;
        }
        sum_fps = s->avg;
        low1_cache = s->low1;
        return s;
    }
};

GameEngine::GameEngine() : impl_(std::make_unique<Impl>()) {}

GameEngine::~GameEngine() { stop(); }

void GameEngine::start(std::function<void()> on_change) {
    if (thread_.joinable()) return;
    on_change_ = std::move(on_change);
    stopping_ = false;
    thread_ = std::thread([this] { run(); });
}

void GameEngine::stop() {
    if (!thread_.joinable()) return;
    stopping_ = true;
    SetEvent(impl_->wake);
    thread_.join();
}

void GameEngine::set_demand(bool on) {
    if (wanted_.exchange(on) != on) SetEvent(impl_->wake);
}

std::shared_ptr<const GameSnapshot> GameEngine::snapshot() const {
    std::lock_guard lock(mutex_);
    return snapshot_ ? snapshot_ : std::make_shared<const GameSnapshot>();
}

void GameEngine::run() {
    SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_BELOW_NORMAL);
    bool open = false;
    uint64_t retry_at = 0;
    GameSnapshot::State failure = GameSnapshot::State::Idle;
    uint64_t revision = 0;
    auto publish = [&](std::shared_ptr<GameSnapshot> s) {
        s->revision = ++revision;
        {
            std::lock_guard lock(mutex_);
            snapshot_ = std::move(s);
        }
        if (on_change_) on_change_();
    };
    while (!stopping_) {
        if (!wanted_) {
            if (open) impl_->close();
            open = false;
            retry_at = 0;
            auto off = std::make_shared<GameSnapshot>();
            off->last = impl_->last;
            publish(off);
            WaitForSingleObject(impl_->wake, INFINITE);
            continue;
        }
        if (!open && now_ms() >= retry_at) {
            failure = impl_->open();
            open = failure == GameSnapshot::State::Idle;
            // Permission arrives with a new sign-in; look again now and then.
            if (!open) retry_at = now_ms() + 30'000;
        }
        if (open) {
            publish(impl_->tick());
        } else {
            auto s = std::make_shared<GameSnapshot>();
            s->state = failure;
            publish(s);
        }
        WaitForSingleObject(impl_->wake, 1000);
    }
    if (open) impl_->close();
}

bool GameEngine::allowed() {
    BYTE group[SECURITY_MAX_SID_SIZE];
    DWORD size = sizeof group;
    BOOL member = FALSE;
    if (CreateWellKnownSid(WinBuiltinPerfLoggingUsersSid, nullptr, group, &size) &&
        CheckTokenMembership(nullptr, group, &member) && member)
        return true;
    size = sizeof group;
    member = FALSE;
    return CreateWellKnownSid(WinBuiltinAdministratorsSid, nullptr, group, &size) &&
           CheckTokenMembership(nullptr, group, &member) && member;
}

bool GameEngine::request_permission() {
    // Who to add: this account, as DOMAIN\name.
    HANDLE token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return false;
    std::vector<uint8_t> buffer(256);
    DWORD needed = 0;
    if (!GetTokenInformation(token, TokenUser, buffer.data(), static_cast<DWORD>(buffer.size()), &needed)) {
        buffer.resize(needed);
        if (!GetTokenInformation(token, TokenUser, buffer.data(), static_cast<DWORD>(buffer.size()), &needed)) {
            CloseHandle(token);
            return false;
        }
    }
    CloseHandle(token);
    auto account = [](PSID sid, bool with_domain) -> std::wstring {
        wchar_t name[256], domain[256];
        DWORD n = 256, d = 256;
        SID_NAME_USE use;
        if (!LookupAccountSidW(nullptr, sid, name, &n, domain, &d, &use)) return {};
        return with_domain && domain[0] ? std::wstring(domain) + L"\\" + name : std::wstring(name);
    };
    std::wstring user = account(reinterpret_cast<TOKEN_USER*>(buffer.data())->User.Sid, true);
    // The group's name is translated on other languages of Windows; its SID never changes.
    BYTE group_sid[SECURITY_MAX_SID_SIZE];
    DWORD sid_size = sizeof group_sid;
    if (!CreateWellKnownSid(WinBuiltinPerfLoggingUsersSid, nullptr, group_sid, &sid_size)) return false;
    std::wstring group = account(group_sid, false);
    if (user.empty() || group.empty() || user.find(L'"') != std::wstring::npos || group.find(L'"') != std::wstring::npos)
        return false;

    wchar_t system[MAX_PATH];
    UINT len = GetSystemDirectoryW(system, MAX_PATH);
    if (len == 0 || len >= MAX_PATH) return false;
    std::wstring net = std::wstring(system) + L"\\net.exe";
    std::wstring args = L"localgroup \"" + group + L"\" \"" + user + L"\" /add";
    SHELLEXECUTEINFOW info{};
    info.cbSize = sizeof info;
    info.fMask = SEE_MASK_NOCLOSEPROCESS;
    info.lpVerb = L"runas";
    info.lpFile = net.c_str();
    info.lpParameters = args.c_str();
    info.nShow = SW_HIDE;
    if (!ShellExecuteExW(&info)) return false;
    DWORD code = 1;
    if (info.hProcess) {
        WaitForSingleObject(info.hProcess, 30'000);
        GetExitCodeProcess(info.hProcess, &code);
        CloseHandle(info.hProcess);
    }
    // 2 means "already a member", which is fine too.
    return code == 0 || code == 2;
}

}  // namespace hl
