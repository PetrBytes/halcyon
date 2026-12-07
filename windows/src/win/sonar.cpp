#include <windows.h>

#include <winhttp.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>

#include "../core/json.h"
#include "sonar.h"
#include "util.h"

namespace hl {

namespace {

constexpr size_t kMaxBody = 512 * 1024;
constexpr uint64_t kPollEvery = 1000;
constexpr uint64_t kFindEvery = 5000;
constexpr uint64_t kChatMixRetry = 30000;
const char* const kChannels[] = {"master", "game", "chatRender", "media", "aux", "chatCapture"};

struct Endpoint {
    std::wstring host;
    INTERNET_PORT port = 0;
    bool tls = false;
    bool valid() const { return port != 0; }
};

/// Accepts "127.0.0.1:6327" or "http://127.0.0.1:53186" and nothing that isn't this PC.
bool parse_local(std::string text, bool tls_by_default, Endpoint& out) {
    bool tls = tls_by_default;
    if (text.rfind("https://", 0) == 0) {
        tls = true;
        text.erase(0, 8);
    } else if (text.rfind("http://", 0) == 0) {
        tls = false;
        text.erase(0, 7);
    }
    while (!text.empty() && text.back() == '/') text.pop_back();
    size_t colon = text.rfind(':');
    if (colon == std::string::npos) return false;
    std::string host = text.substr(0, colon);
    int port = std::atoi(text.c_str() + colon + 1);
    if ((host != "127.0.0.1" && host != "localhost") || port <= 0 || port > 65535) return false;
    out.host = L"127.0.0.1";
    out.port = static_cast<INTERNET_PORT>(port);
    out.tls = tls;
    return true;
}

class Http {
public:
    Http() {
        session_ = WinHttpOpen(L"HalcyonLink", WINHTTP_ACCESS_TYPE_NO_PROXY, WINHTTP_NO_PROXY_NAME,
                               WINHTTP_NO_PROXY_BYPASS, 0);
        if (session_) WinHttpSetTimeouts(session_, 500, 500, 1000, 1500);
    }
    ~Http() {
        if (session_) WinHttpCloseHandle(session_);
    }

    /// Returns the HTTP status, or 0 when the request couldn't be made at all.
    int request(const Endpoint& to, const wchar_t* verb, const std::wstring& path, std::string* body) {
        if (!session_ || !to.valid()) return 0;
        int status = 0;
        HINTERNET connection = WinHttpConnect(session_, to.host.c_str(), to.port, 0);
        HINTERNET request = connection ? WinHttpOpenRequest(connection, verb, path.c_str(), nullptr,
                                                            WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES,
                                                            to.tls ? WINHTTP_FLAG_SECURE : 0)
                                       : nullptr;
        if (request) {
            if (to.tls) {
                // GG signs its own certificate for 127.0.0.1. `to` can only be this PC.
                DWORD flags = SECURITY_FLAG_IGNORE_UNKNOWN_CA | SECURITY_FLAG_IGNORE_CERT_CN_INVALID |
                              SECURITY_FLAG_IGNORE_CERT_DATE_INVALID | SECURITY_FLAG_IGNORE_CERT_WRONG_USAGE;
                WinHttpSetOption(request, WINHTTP_OPTION_SECURITY_FLAGS, &flags, sizeof flags);
            }
            if (WinHttpSendRequest(request, WINHTTP_NO_ADDITIONAL_HEADERS, 0, WINHTTP_NO_REQUEST_DATA, 0, 0, 0) &&
                WinHttpReceiveResponse(request, nullptr)) {
                DWORD code = 0, size = sizeof code;
                if (WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                                        WINHTTP_HEADER_NAME_BY_INDEX, &code, &size, WINHTTP_NO_HEADER_INDEX))
                    status = static_cast<int>(code);
                if (body) {
                    body->clear();
                    char chunk[8192];
                    DWORD got = 0;
                    while (WinHttpReadData(request, chunk, sizeof chunk, &got) && got > 0) {
                        if (body->size() + got > kMaxBody) {
                            status = 0;
                            break;
                        }
                        body->append(chunk, got);
                    }
                }
            }
        }
        if (request) WinHttpCloseHandle(request);
        if (connection) WinHttpCloseHandle(connection);
        return status;
    }

private:
    HINTERNET session_ = nullptr;
};

const json::Value* walk(const json::Value* node, std::initializer_list<const char*> keys) {
    for (const char* key : keys) {
        if (!node || !node->is_object()) return nullptr;
        node = node->find(key);
    }
    return node;
}

bool same(const SonarSnapshot& a, const SonarSnapshot& b) {
    if (a.running != b.running || a.mode != b.mode || a.channels.size() != b.channels.size() ||
        a.chat_mix.has_value() != b.chat_mix.has_value())
        return false;
    if (a.chat_mix && std::fabs(*a.chat_mix - *b.chat_mix) > 0.0005f) return false;
    for (size_t i = 0; i < a.channels.size(); i++) {
        if (a.channels[i].id != b.channels[i].id || a.channels[i].muted != b.channels[i].muted ||
            std::fabs(a.channels[i].volume - b.channels[i].volume) > 0.0005f)
            return false;
    }
    return true;
}

}  // namespace

const SonarChannel* SonarSnapshot::channel(const std::string& id) const {
    for (const SonarChannel& c : channels) {
        if (c.id == id) return &c;
    }
    return nullptr;
}

struct SonarEngine::Impl {
    struct Command {
        std::string id;  // empty = ChatMix
        std::optional<float> volume;
        std::optional<bool> muted;
    };

    std::thread thread;
    HANDLE wake = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    std::atomic<bool> stopping{false}, wanted{false};
    std::function<void()> on_change;

    mutable std::mutex mutex;
    std::shared_ptr<const SonarSnapshot> published = std::make_shared<SonarSnapshot>();
    std::vector<Command> commands;

    // Worker thread only.
    Http http;
    Endpoint sonar;
    std::string mode = "classic";
    uint64_t find_after = 0, chat_mix_after = 0;
    uint64_t revision = 0;

    ~Impl() { CloseHandle(wake); }

    /// GG writes its address to a file; GG then says where Sonar listens.
    bool find() {
        sonar = {};
        wchar_t base[MAX_PATH];
        DWORD n = GetEnvironmentVariableW(L"ProgramData", base, MAX_PATH);
        if (n == 0 || n >= MAX_PATH) return false;
        std::string text;
        if (!read_file(std::wstring(base) + L"\\SteelSeries\\GG\\coreProps.json", text, 64 * 1024)) return false;
        if (text.rfind("\xEF\xBB\xBF", 0) == 0) text.erase(0, 3);
        json::Value props;
        Endpoint gg;
        if (!json::parse(text, props, {4, 64})) return false;
        const std::string* address = props.string_at("ggEncryptedAddress");
        if (!address || !parse_local(*address, true, gg)) return false;

        std::string body;
        json::Value apps;
        if (http.request(gg, L"GET", L"/subApps", &body) != 200 || !json::parse(body, apps, {12, 4096})) return false;
        const json::Value* entry = walk(&apps, {"subApps", "sonar"});
        if (!entry || !entry->bool_at("isEnabled").value_or(false) || !entry->bool_at("isRunning").value_or(false))
            return false;
        const json::Value* metadata = entry->find("metadata");
        const std::string* web = metadata ? metadata->string_at("webServerAddress") : nullptr;
        return web && parse_local(*web, false, sonar);
    }

    bool poll(SonarSnapshot& out) {
        std::string body;
        if (http.request(sonar, L"GET", L"/mode", &body) != 200) return false;
        mode = body.find("stream") != std::string::npos ? "stream" : "classic";
        out.mode = mode;

        bool stream = mode == "stream";
        json::Value settings;
        if (http.request(sonar, L"GET", stream ? L"/volumeSettings/streamer" : L"/volumeSettings/classic", &body) !=
                200 ||
            !json::parse(body, settings, {12, 1024}))
            return false;
        for (const char* id : kChannels) {
            bool master = std::string_view(id) == "master";
            const json::Value* node = master ? walk(&settings, {"masters"}) : walk(&settings, {"devices", id});
            // In streamer mode there are two mixes; this is the one you hear yourself.
            node = stream ? walk(node, {"stream", "monitoring"}) : walk(node, {"classic"});
            if (!node || !node->is_object()) continue;
            auto volume = node->number_at("volume");
            if (!volume) continue;
            out.channels.push_back({id, static_cast<float>(std::clamp(*volume, 0.0, 1.0)),
                                    node->bool_at("muted").value_or(false)});
        }

        uint64_t t = now_ms();
        if (t >= chat_mix_after) {
            json::Value mix;
            if (http.request(sonar, L"GET", L"/chatMix", &body) == 200 && json::parse(body, mix, {4, 32})) {
                const std::string* state = mix.string_at("state");
                auto balance = mix.number_at("balance");
                if (balance && (!state || *state == "enabled"))
                    out.chat_mix = static_cast<float>(std::clamp(*balance, -1.0, 1.0));
            }
            // Most headsets have no ChatMix. Don't keep asking every second.
            if (!out.chat_mix) chat_mix_after = t + kChatMixRetry;
        }
        out.running = !out.channels.empty();
        return out.running;
    }

    void apply(const Command& c) {
        wchar_t path[160];
        if (c.id.empty()) {
            if (!c.volume) return;
            std::swprintf(path, 160, L"/chatMix?balance=%.3f", static_cast<double>(std::clamp(*c.volume, -1.0f, 1.0f)));
            http.request(sonar, L"PUT", path, nullptr);
            return;
        }
        bool known = false;
        for (const char* id : kChannels) known |= c.id == id;
        if (!known) return;
        bool stream = mode == "stream";
        std::wstring base = stream ? L"/volumeSettings/streamer/monitoring/" : L"/volumeSettings/classic/";
        base += widen(c.id);
        if (c.volume) {
            std::swprintf(path, 160, L"/%ls/%.3f", stream ? L"volume" : L"Volume",
                          static_cast<double>(std::clamp(*c.volume, 0.0f, 1.0f)));
            http.request(sonar, L"PUT", base + path, nullptr);
        }
        if (c.muted) {
            std::swprintf(path, 160, L"/%ls/%ls", stream ? L"isMuted" : L"Mute", *c.muted ? L"true" : L"false");
            http.request(sonar, L"PUT", base + path, nullptr);
        }
    }

    void publish(std::shared_ptr<SonarSnapshot> next) {
        {
            std::lock_guard lock(mutex);
            if (same(*published, *next)) return;
            next->revision = ++revision;
            published = std::move(next);
        }
        if (on_change) on_change();
    }

    void run() {
        uint64_t next_poll = 0;
        bool primed = false;  // one look at start
        while (!stopping) {
            std::vector<Command> batch;
            {
                std::lock_guard lock(mutex);
                batch.swap(commands);
            }
            if (!wanted && batch.empty() && primed) {
                next_poll = 0;
                WaitForSingleObject(wake, INFINITE);
                continue;
            }
            uint64_t t = now_ms();
            if (!sonar.valid() && t >= find_after) {
                if (!find()) find_after = t + kFindEvery;
            }
            if (sonar.valid() && !batch.empty()) {
                // A drag sends many values for one slider: only the last one matters.
                std::vector<Command> latest;
                for (Command& c : batch) {
                    auto it = std::find_if(latest.begin(), latest.end(), [&](const Command& l) { return l.id == c.id; });
                    if (it == latest.end()) {
                        latest.push_back(std::move(c));
                    } else {
                        if (c.volume) it->volume = c.volume;
                        if (c.muted) it->muted = c.muted;
                    }
                }
                for (const Command& c : latest) apply(c);
                next_poll = 0;
            }
            if (t >= next_poll) {
                auto next = std::make_shared<SonarSnapshot>();
                if (sonar.valid() && !poll(*next)) {
                    // Sonar went away, or restarted on another port.
                    *next = {};
                    sonar = {};
                    find_after = t + 1000;
                }
                publish(std::move(next));
                next_poll = t + kPollEvery;
                primed = true;
            }
            t = now_ms();
            WaitForSingleObject(wake, next_poll > t ? static_cast<DWORD>(next_poll - t) : 0);
        }
    }
};

SonarEngine::SonarEngine() : impl_(std::make_unique<Impl>()) {}

SonarEngine::~SonarEngine() { stop(); }

void SonarEngine::start(std::function<void()> on_change) {
    if (impl_->thread.joinable()) return;
    impl_->on_change = std::move(on_change);
    impl_->stopping = false;
    impl_->thread = std::thread([this] { impl_->run(); });
}

void SonarEngine::stop() {
    if (!impl_->thread.joinable()) return;
    impl_->stopping = true;
    SetEvent(impl_->wake);
    impl_->thread.join();
}

void SonarEngine::set_demand(bool wanted) {
    if (impl_->wanted.exchange(wanted) != wanted) SetEvent(impl_->wake);
}

std::shared_ptr<const SonarSnapshot> SonarEngine::snapshot() const {
    std::lock_guard lock(impl_->mutex);
    return impl_->published;
}

void SonarEngine::set_channel(const std::string& id, std::optional<float> volume, std::optional<bool> muted) {
    if (id.empty()) return;
    {
        std::lock_guard lock(impl_->mutex);
        if (impl_->commands.size() < 256) impl_->commands.push_back({id, volume, muted});
    }
    SetEvent(impl_->wake);
}

void SonarEngine::set_chat_mix(float value) {
    {
        std::lock_guard lock(impl_->mutex);
        if (impl_->commands.size() < 256) impl_->commands.push_back({std::string(), value, std::nullopt});
    }
    SetEvent(impl_->wake);
}

}  // namespace hl
