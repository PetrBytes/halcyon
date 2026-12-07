#include <windows.h>

#include <objbase.h>

#include <audioclient.h>
#include <audiopolicy.h>
#include <endpointvolume.h>
#include <mmdeviceapi.h>
#include <propidl.h>
#include <propsys.h>
#include <shellapi.h>
#include <shlobj.h>
#include <wincodec.h>

#include <algorithm>
#include <cmath>
#include <cwchar>
#include <cwctype>
#include <unordered_map>

#include "../core/proto.h"
#include "audio.h"
#include "util.h"

// The toolchain's headers name this interface but leave it undefined.
struct IAudioMeterInformation : IUnknown {
    virtual HRESULT STDMETHODCALLTYPE GetPeakValue(float* peak) = 0;
    virtual HRESULT STDMETHODCALLTYPE GetMeteringChannelCount(UINT* count) = 0;
    virtual HRESULT STDMETHODCALLTYPE GetChannelsPeakValues(UINT32 count, float* peaks) = 0;
    virtual HRESULT STDMETHODCALLTYPE QueryHardwareSupport(DWORD* mask) = 0;
};

namespace hl {

namespace {

const GUID kMeterInformation = {0xc02216f6, 0x8c67, 0x4b5b, {0x9d, 0x00, 0xd0, 0x08, 0xe7, 0x3e, 0x00, 0x64}};

constexpr uint64_t kDevicesEvery = 2000;
constexpr uint64_t kSessionsEvery = 1000;
constexpr uint64_t kVolumesEvery = 200;
constexpr uint64_t kLevelsEvery = 40;
constexpr size_t kMaxIcon = 48 * 1024;
/// An app on a device other than the default one stays listed this long after it last played.
constexpr uint64_t kHeardFor = 5 * 60 * 1000;

const PROPERTYKEY kFriendlyName = {{0xa45c254e, 0xdf1c, 0x4efd, {0x80, 0x20, 0x67, 0xd1, 0x46, 0xa8, 0x50, 0xe0}}, 14};
const GUID kWicFactory = {0xcacaf262, 0x9370, 0x4615, {0xa1, 0x3b, 0x9f, 0x55, 0x39, 0xda, 0x4c, 0x0a}};
const GUID kPngContainer = {0x1b7cfaf4, 0x713f, 0x473c, {0xbb, 0xcd, 0x61, 0x37, 0x42, 0x5f, 0xae, 0xaf}};
const GUID kBgra32 = {0x6fddc324, 0x4e03, 0x4bfe, {0xb1, 0x85, 0x3d, 0x77, 0x76, 0x8d, 0xc9, 0x0f}};

// Windows has no public call for changing the default output device. This is the
// interface the Sound control panel itself uses; it has been stable since Windows 7.
const GUID kPolicyConfigClient = {0x870af99c, 0x171d, 0x4f9e, {0xaf, 0x0d, 0xe6, 0x3d, 0xf4, 0x0c, 0x2b, 0xc9}};
const GUID kPolicyConfig = {0xf8679f50, 0x850a, 0x41cf, {0x9c, 0x72, 0x43, 0x0f, 0x29, 0x02, 0x90, 0xc8}};
struct IPolicyConfig : IUnknown {
    virtual HRESULT STDMETHODCALLTYPE GetMixFormat(PCWSTR, void**) = 0;
    virtual HRESULT STDMETHODCALLTYPE GetDeviceFormat(PCWSTR, INT, void**) = 0;
    virtual HRESULT STDMETHODCALLTYPE ResetDeviceFormat(PCWSTR) = 0;
    virtual HRESULT STDMETHODCALLTYPE SetDeviceFormat(PCWSTR, void*, void*) = 0;
    virtual HRESULT STDMETHODCALLTYPE GetProcessingPeriod(PCWSTR, INT, PINT64, PINT64) = 0;
    virtual HRESULT STDMETHODCALLTYPE SetProcessingPeriod(PCWSTR, PINT64) = 0;
    virtual HRESULT STDMETHODCALLTYPE GetShareMode(PCWSTR, void*) = 0;
    virtual HRESULT STDMETHODCALLTYPE SetShareMode(PCWSTR, void*) = 0;
    virtual HRESULT STDMETHODCALLTYPE GetPropertyValue(PCWSTR, const PROPERTYKEY&, PROPVARIANT*) = 0;
    virtual HRESULT STDMETHODCALLTYPE SetPropertyValue(PCWSTR, const PROPERTYKEY&, PROPVARIANT*) = 0;
    virtual HRESULT STDMETHODCALLTYPE SetDefaultEndpoint(PCWSTR, ERole) = 0;
    virtual HRESULT STDMETHODCALLTYPE SetEndpointVisibility(PCWSTR, INT) = 0;
};

std::wstring lower(std::wstring text) {
    for (wchar_t& c : text) c = static_cast<wchar_t>(std::towlower(c));
    return text;
}

std::wstring process_path(DWORD pid) {
    HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (!process) return {};
    wchar_t buffer[1024];
    DWORD size = 1024;
    std::wstring path;
    if (QueryFullProcessImageNameW(process, 0, buffer, &size)) path.assign(buffer, size);
    CloseHandle(process);
    return path;
}

/// "C:\Program Files\App\app.exe" -> "app"
std::wstring base_name(const std::wstring& path) {
    size_t slash = path.find_last_of(L"\\/");
    std::wstring name = slash == std::wstring::npos ? path : path.substr(slash + 1);
    if (name.size() > 4 && lower(name.substr(name.size() - 4)) == L".exe") name.resize(name.size() - 4);
    return name;
}

/// The friendly name a program gives itself, e.g. "Google Chrome".
std::string file_description(const std::wstring& path) {
    DWORD ignored = 0;
    DWORD size = GetFileVersionInfoSizeW(path.c_str(), &ignored);
    if (size == 0 || size > (1u << 20)) return {};
    std::vector<uint8_t> data(size);
    if (!GetFileVersionInfoW(path.c_str(), 0, size, data.data())) return {};
    struct Translation {
        WORD language, codepage;
    };
    void* found = nullptr;
    UINT bytes = 0;
    if (!VerQueryValueW(data.data(), L"\\VarFileInfo\\Translation", &found, &bytes) || bytes < sizeof(Translation))
        return {};
    const auto* translation = static_cast<const Translation*>(found);
    wchar_t key[64];
    std::swprintf(key, 64, L"\\StringFileInfo\\%04x%04x\\FileDescription", translation->language,
                  translation->codepage);
    UINT chars = 0;
    if (!VerQueryValueW(data.data(), key, &found, &chars) || chars == 0) return {};
    const auto* text = static_cast<const wchar_t*>(found);
    return narrow(std::wstring_view(text, wcsnlen(text, chars)));
}

}  // namespace

const AudioDevice* AudioSnapshot::device(const std::string& id) const {
    for (const AudioDevice& d : devices) {
        if (d.id == id) return &d;
    }
    return nullptr;
}

const AudioSession* AudioSnapshot::session(const std::string& id) const {
    for (const AudioSession& s : sessions) {
        if (s.id == id) return &s;
    }
    return nullptr;
}

struct AudioEngine::Impl {
    struct Command {
        bool device = false;
        std::string id;
        std::optional<float> volume;
        std::optional<bool> muted;
        bool make_default = false;
        bool toggle_default = false;
    };
    struct Meta {
        std::string name;
        std::shared_ptr<const Bytes> icon;
    };
    struct Group {
        std::string id, name;
        std::wstring key;
        uint32_t pid = 0;
        bool system = false, active = false;
        std::vector<Com<ISimpleAudioVolume>> volumes;
        std::vector<Com<IAudioMeterInformation>> meters;
        std::shared_ptr<const Bytes> icon;
        float volume = 0;
        bool muted = false;
        bool shown = false;
    };
    struct Device {
        std::wstring endpoint;
        std::string id, name;
        Com<IMMDevice> device;
        Com<IAudioEndpointVolume> volume;
        Com<IAudioMeterInformation> meter;
        std::vector<Group> groups;
        float level = 0;
        bool muted = false;
    };

    std::thread thread;
    HANDLE wake = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    std::atomic<bool> stopping{false}, want_state{false}, want_levels{false};
    std::function<void()> on_change;

    mutable std::mutex mutex;
    std::shared_ptr<const AudioSnapshot> published = std::make_shared<AudioSnapshot>();
    AudioLevels levels;
    std::vector<Command> commands;

    // Audio thread only.
    Com<IMMDeviceEnumerator> enumerator;
    Com<IWICImagingFactory> wic;
    std::vector<Device> devices;
    std::wstring default_endpoint;
    std::unordered_map<std::wstring, Meta> meta;
    std::unordered_map<std::string, uint64_t> heard;  // session id -> when it last played
    uint64_t revision = 0;

    ~Impl() { CloseHandle(wake); }

    // ------------------------------------------------------------ app names and icons

    std::shared_ptr<const Bytes> icon_png(const std::wstring& path) {
        if (!wic) return nullptr;
        HICON icon = nullptr;
        if (FAILED(SHDefExtractIconW(path.c_str(), 0, 0, &icon, nullptr, 48)) || !icon) return nullptr;
        std::shared_ptr<const Bytes> out;
        Com<IWICBitmap> bitmap;
        Com<IStream> stream;
        Com<IWICBitmapEncoder> encoder;
        Com<IWICBitmapFrameEncode> frame;
        UINT width = 0, height = 0;
        WICPixelFormatGUID format = kBgra32;
        if (SUCCEEDED(wic->CreateBitmapFromHICON(icon, bitmap.put())) &&
            SUCCEEDED(bitmap->GetSize(&width, &height)) &&
            SUCCEEDED(CreateStreamOnHGlobal(nullptr, TRUE, stream.put())) &&
            SUCCEEDED(wic->CreateEncoder(kPngContainer, nullptr, encoder.put())) &&
            SUCCEEDED(encoder->Initialize(stream.get(), WICBitmapEncoderNoCache)) &&
            SUCCEEDED(encoder->CreateNewFrame(frame.put(), nullptr)) && SUCCEEDED(frame->Initialize(nullptr)) &&
            SUCCEEDED(frame->SetSize(width, height)) && SUCCEEDED(frame->SetPixelFormat(&format)) &&
            SUCCEEDED(frame->WriteSource(bitmap.get(), nullptr)) && SUCCEEDED(frame->Commit()) &&
            SUCCEEDED(encoder->Commit())) {
            STATSTG stat{};
            HGLOBAL memory = nullptr;
            if (SUCCEEDED(stream->Stat(&stat, STATFLAG_NONAME)) && stat.cbSize.QuadPart > 0 &&
                stat.cbSize.QuadPart <= static_cast<LONGLONG>(kMaxIcon) &&
                SUCCEEDED(GetHGlobalFromStream(stream.get(), &memory))) {
                if (const auto* bytes = static_cast<const uint8_t*>(GlobalLock(memory))) {
                    out = std::make_shared<const Bytes>(bytes, bytes + stat.cbSize.QuadPart);
                    GlobalUnlock(memory);
                }
            }
        }
        DestroyIcon(icon);
        return out;
    }

    const Meta& describe(const std::wstring& key, const std::wstring& path, bool have_file) {
        auto found = meta.find(key);
        if (found != meta.end()) return found->second;
        if (meta.size() > 256) meta.clear();
        Meta m;
        if (have_file) {
            m.name = proto::clean_name(file_description(path), "");
            m.icon = icon_png(path);
        }
        if (m.name.empty()) m.name = proto::clean_name(narrow(base_name(path)), "App");
        return meta.emplace(key, std::move(m)).first->second;
    }

    // ------------------------------------------------------------ what exists

    /// Returns true when the set of devices changed.
    bool refresh_devices() {
        if (!enumerator) return false;
        Com<IMMDeviceCollection> collection;
        if (FAILED(enumerator->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, collection.put()))) return false;
        UINT count = 0;
        collection->GetCount(&count);
        std::vector<Device> next;
        bool changed = false;
        for (UINT i = 0; i < count; i++) {
            Com<IMMDevice> device;
            LPWSTR raw = nullptr;
            if (FAILED(collection->Item(i, device.put())) || FAILED(device->GetId(&raw)) || !raw) continue;
            std::wstring endpoint = raw;
            CoTaskMemFree(raw);
            auto old = std::find_if(devices.begin(), devices.end(),
                                    [&](const Device& d) { return d.endpoint == endpoint; });
            if (old != devices.end()) {
                next.push_back(std::move(*old));
                continue;
            }
            Device d;
            d.endpoint = endpoint;
            d.id = short_id('d', endpoint);
            d.device = device;
            device->Activate(__uuidof(IAudioEndpointVolume), CLSCTX_ALL, nullptr, d.volume.put_void());
            device->Activate(kMeterInformation, CLSCTX_ALL, nullptr, d.meter.put_void());
            Com<IPropertyStore> properties;
            if (SUCCEEDED(device->OpenPropertyStore(STGM_READ, properties.put()))) {
                PROPVARIANT value;
                PropVariantInit(&value);
                if (SUCCEEDED(properties->GetValue(kFriendlyName, &value)) && value.vt == VT_LPWSTR && value.pwszVal)
                    d.name = narrow(value.pwszVal);
                PropVariantClear(&value);
            }
            d.name = proto::clean_name(d.name, "Speakers", 96);
            if (!d.volume) continue;
            next.push_back(std::move(d));
            changed = true;
        }
        changed |= next.size() != devices.size();
        devices = std::move(next);

        std::wstring now_default;
        Com<IMMDevice> device;
        LPWSTR raw = nullptr;
        if (SUCCEEDED(enumerator->GetDefaultAudioEndpoint(eRender, eMultimedia, device.put())) &&
            SUCCEEDED(device->GetId(&raw)) && raw) {
            now_default = raw;
            CoTaskMemFree(raw);
        }
        default_endpoint = now_default;
        return changed;
    }

    void refresh_sessions(Device& d) {
        // A fresh session manager each time: one that has been held for a while doesn't
        // list sessions that started after it was created.
        Com<IAudioSessionManager2> manager;
        Com<IAudioSessionEnumerator> list;
        if (FAILED(d.device->Activate(__uuidof(IAudioSessionManager2), CLSCTX_ALL, nullptr, manager.put_void())) ||
            FAILED(manager->GetSessionEnumerator(list.put())))
            return;
        int count = 0;
        list->GetCount(&count);
        std::vector<Group> groups;
        for (int i = 0; i < count; i++) {
            Com<IAudioSessionControl> control;
            if (FAILED(list->GetSession(i, control.put()))) continue;
            Com<IAudioSessionControl2> detail = control.as<IAudioSessionControl2>();
            AudioSessionState state = AudioSessionStateExpired;
            if (!detail || FAILED(control->GetState(&state)) || state == AudioSessionStateExpired) continue;

            bool system = detail->IsSystemSoundsSession() == S_OK;
            DWORD pid = 0;
            detail->GetProcessId(&pid);
            std::wstring path, key;
            bool have_file = false;
            if (system) {
                key = L"*system";
            } else {
                path = pid ? process_path(pid) : std::wstring();
                have_file = !path.empty();
                if (!have_file) {
                    // A process we may not open still names its executable in the session id:
                    // "{device}|\Device\HarddiskVolume3\...\app.exe%b{guid}".
                    LPWSTR raw = nullptr;
                    if (SUCCEEDED(detail->GetSessionIdentifier(&raw)) && raw) {
                        std::wstring id = raw;
                        CoTaskMemFree(raw);
                        size_t start = id.find(L'|');
                        size_t end = id.find(L"%b", start == std::wstring::npos ? 0 : start);
                        if (start != std::wstring::npos && end != std::wstring::npos && end > start + 1)
                            path = id.substr(start + 1, end - start - 1);
                    }
                }
                if (path.empty()) continue;
                key = lower(path);
                // The audio engine's own process: plumbing, not something a person mixes.
                if (lower(base_name(path)) == L"audiodg") continue;
            }

            auto group = std::find_if(groups.begin(), groups.end(), [&](const Group& g) { return g.key == key; });
            if (group == groups.end()) {
                Group g;
                g.key = key;
                g.id = short_id('s', d.endpoint + L"|" + key);
                g.system = system;
                g.pid = pid;
                if (system) {
                    g.name = "System sounds";
                } else {
                    const Meta& m = describe(key, path, have_file);
                    g.name = m.name;
                    g.icon = m.icon;
                }
                groups.push_back(std::move(g));
                group = groups.end() - 1;
            }
            group->active |= state == AudioSessionStateActive;
            if (auto volume = control.as<ISimpleAudioVolume>()) group->volumes.push_back(std::move(volume));
            Com<IAudioMeterInformation> meter;
            if (SUCCEEDED(control->QueryInterface(kMeterInformation, meter.put_void())) && meter)
                group->meters.push_back(std::move(meter));
        }
        std::erase_if(groups, [](const Group& g) { return g.volumes.empty(); });
        std::sort(groups.begin(), groups.end(), [](const Group& a, const Group& b) {
            if (a.system != b.system) return a.system;
            return _stricmp(a.name.c_str(), b.name.c_str()) < 0;
        });
        d.groups = std::move(groups);
    }

    void read_volumes() {
        for (Device& d : devices) {
            float level = 0;
            BOOL muted = FALSE;
            if (SUCCEEDED(d.volume->GetMasterVolumeLevelScalar(&level))) d.level = level;
            if (SUCCEEDED(d.volume->GetMute(&muted))) d.muted = muted != FALSE;
            for (Group& g : d.groups) {
                float loudest = 0;
                bool all_muted = true;
                for (auto& v : g.volumes) {
                    float one = 0;
                    BOOL m = FALSE;
                    if (SUCCEEDED(v->GetMasterVolume(&one))) loudest = std::max(loudest, one);
                    if (SUCCEEDED(v->GetMute(&m)) && !m) all_muted = false;
                }
                g.volume = loudest;
                g.muted = all_muted;
            }
        }
    }

    void read_levels() {
        AudioLevels next;
        for (Device& d : devices) {
            float peak = 0;
            if (d.meter && SUCCEEDED(d.meter->GetPeakValue(&peak))) next.devices.emplace_back(d.id, peak);
            for (Group& g : d.groups) {
                if (!g.shown) continue;
                float loudest = 0;
                for (auto& m : g.meters) {
                    float one = 0;
                    if (SUCCEEDED(m->GetPeakValue(&one))) loudest = std::max(loudest, one);
                }
                next.sessions.emplace_back(g.id, loudest);
            }
        }
        std::lock_guard lock(mutex);
        levels = std::move(next);
    }

    // ------------------------------------------------------------ publishing

    static bool same(const AudioSnapshot& a, const AudioSnapshot& b) {
        auto close = [](float x, float y) { return std::fabs(x - y) < 0.0005f; };
        if (a.devices.size() != b.devices.size() || a.sessions.size() != b.sessions.size()) return false;
        for (size_t i = 0; i < a.devices.size(); i++) {
            const AudioDevice &x = a.devices[i], &y = b.devices[i];
            if (x.id != y.id || x.name != y.name || !close(x.volume, y.volume) || x.muted != y.muted ||
                x.is_default != y.is_default)
                return false;
        }
        for (size_t i = 0; i < a.sessions.size(); i++) {
            const AudioSession &x = a.sessions[i], &y = b.sessions[i];
            if (x.id != y.id || x.name != y.name || !close(x.volume, y.volume) || x.muted != y.muted ||
                x.active != y.active || x.pid != y.pid)
                return false;
        }
        return true;
    }

    void publish() {
        // Programs open sessions on every device they might use. Listing them all is noise,
        // so a device other than the default one only shows what plays on it, or did lately.
        uint64_t t = now_ms();
        std::erase_if(heard, [&](const auto& entry) { return t - entry.second > kHeardFor; });
        auto next = std::make_shared<AudioSnapshot>();
        for (Device& d : devices) {
            bool is_default = d.endpoint == default_endpoint;
            next->devices.push_back({d.id, d.name, d.level, d.muted, is_default});
            for (Group& g : d.groups) {
                if (g.active) heard[g.id] = t;
                g.shown = is_default || heard.count(g.id) != 0;
                if (!g.shown) continue;
                next->sessions.push_back({g.id, d.id, g.name, g.pid, g.volume, g.muted, g.system, g.active, g.icon});
            }
        }
        // The default device first, the rest by name.
        std::stable_sort(next->devices.begin(), next->devices.end(), [](const AudioDevice& a, const AudioDevice& b) {
            if (a.is_default != b.is_default) return a.is_default;
            return _stricmp(a.name.c_str(), b.name.c_str()) < 0;
        });
        {
            std::lock_guard lock(mutex);
            if (same(*published, *next) && published->revision != 0) return;
            next->revision = ++revision;
            published = std::move(next);
        }
        if (on_change) on_change();
    }

    // ------------------------------------------------------------ changes

    void make_default(const std::wstring& endpoint) {
        Com<IPolicyConfig> policy;
        if (FAILED(CoCreateInstance(kPolicyConfigClient, nullptr, CLSCTX_ALL, kPolicyConfig, policy.put_void())))
            return;
        policy->SetDefaultEndpoint(endpoint.c_str(), eConsole);
        policy->SetDefaultEndpoint(endpoint.c_str(), eMultimedia);
    }

    void apply(const Command& c) {
        for (Device& d : devices) {
            if (c.toggle_default) {
                if (d.endpoint != default_endpoint) continue;
                BOOL muted = FALSE;
                if (SUCCEEDED(d.volume->GetMute(&muted))) d.volume->SetMute(!muted, nullptr);
                return;
            }
            if (c.device) {
                if (d.id != c.id) continue;
                if (c.volume) d.volume->SetMasterVolumeLevelScalar(std::clamp(*c.volume, 0.0f, 1.0f), nullptr);
                if (c.muted) d.volume->SetMute(*c.muted, nullptr);
                if (c.make_default) make_default(d.endpoint);
                return;
            }
            for (Group& g : d.groups) {
                if (g.id != c.id) continue;
                for (auto& v : g.volumes) {
                    if (c.volume) v->SetMasterVolume(std::clamp(*c.volume, 0.0f, 1.0f), nullptr);
                    if (c.muted) v->SetMute(*c.muted, nullptr);
                }
                return;
            }
        }
    }

    void post(Command c) {
        {
            std::lock_guard lock(mutex);
            if (commands.size() < 256) commands.push_back(std::move(c));
        }
        SetEvent(wake);
    }

    void run() {
        CoInitializeEx(nullptr, COINIT_MULTITHREADED);
        CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, __uuidof(IMMDeviceEnumerator),
                         enumerator.put_void());
        CoCreateInstance(kWicFactory, nullptr, CLSCTX_INPROC_SERVER, __uuidof(IWICImagingFactory), wic.put_void());

        uint64_t next_devices = 0, next_sessions = 0, next_volumes = 0, next_levels = 0;
        bool primed = false;  // one look at start, so the mixer has something to show when first opened
        while (!stopping) {
            std::vector<Command> batch;
            {
                std::lock_guard lock(mutex);
                batch.swap(commands);
            }
            bool state = want_state, meters = want_levels;
            if (!state && !meters && batch.empty() && primed) {
                // Nobody is looking. Start from scratch when they come back.
                next_devices = next_sessions = next_volumes = next_levels = 0;
                WaitForSingleObject(wake, INFINITE);
                continue;
            }
            uint64_t t = now_ms();
            if (t >= next_devices) {
                if (refresh_devices()) next_sessions = 0;
                next_devices = t + kDevicesEvery;
            }
            if (t >= next_sessions) {
                for (Device& d : devices) refresh_sessions(d);
                next_sessions = t + kSessionsEvery;
                next_volumes = 0;
            }
            if (!batch.empty()) {
                for (const Command& c : batch) apply(c);
                if (std::any_of(batch.begin(), batch.end(), [](const Command& c) { return c.make_default; }))
                    refresh_devices();
                next_volumes = 0;
            }
            if (t >= next_volumes) {
                read_volumes();
                publish();
                primed = true;
                next_volumes = t + kVolumesEvery;
            }
            if (meters && t >= next_levels) {
                read_levels();
                next_levels = t + kLevelsEvery;
            }
            uint64_t due = std::min({next_devices, next_sessions, next_volumes});
            if (meters) due = std::min(due, next_levels);
            t = now_ms();
            WaitForSingleObject(wake, due > t ? static_cast<DWORD>(due - t) : 0);
        }
        devices.clear();
        enumerator.reset();
        wic.reset();
        CoUninitialize();
    }
};

AudioEngine::AudioEngine() : impl_(std::make_unique<Impl>()) {}

AudioEngine::~AudioEngine() { stop(); }

void AudioEngine::start(std::function<void()> on_change) {
    if (impl_->thread.joinable()) return;
    impl_->on_change = std::move(on_change);
    impl_->stopping = false;
    impl_->thread = std::thread([this] { impl_->run(); });
}

void AudioEngine::stop() {
    if (!impl_->thread.joinable()) return;
    impl_->stopping = true;
    SetEvent(impl_->wake);
    impl_->thread.join();
}

void AudioEngine::set_demand(bool state, bool levels) {
    bool changed = impl_->want_state.exchange(state) != state;
    changed |= impl_->want_levels.exchange(levels) != levels;
    if (changed) SetEvent(impl_->wake);
}

std::shared_ptr<const AudioSnapshot> AudioEngine::snapshot() const {
    std::lock_guard lock(impl_->mutex);
    return impl_->published;
}

AudioLevels AudioEngine::levels() const {
    std::lock_guard lock(impl_->mutex);
    return impl_->levels;
}

void AudioEngine::set_session(const std::string& id, std::optional<float> volume, std::optional<bool> muted) {
    impl_->post({false, id, volume, muted, false});
}

void AudioEngine::set_device(const std::string& id, std::optional<float> volume, std::optional<bool> muted,
                             bool make_default) {
    impl_->post({true, id, volume, muted, make_default});
}

void AudioEngine::toggle_default_mute() {
    Impl::Command c;
    c.toggle_default = true;
    impl_->post(std::move(c));
}

}  // namespace hl
