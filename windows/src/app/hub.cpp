#include "hub.h"

#include <windows.h>

#include <algorithm>
#include <cmath>
#include <iterator>

#include "../core/json.h"
#include "../win/util.h"

namespace hl {

namespace {

constexpr size_t kIconBudget = 600 * 1024;  // base64 bytes of icons per `audio` message
const wchar_t kRunKey[] = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
const wchar_t kRunValue[] = L"HalcyonLink";

double round_to(double value, double steps) { return std::round(value * steps) / steps; }

std::atomic<bool> dry_run{false};  // `--dry-run`, for tests

std::wstring settings_path() { return data_dir() + L"\\settings.json"; }

}  // namespace

Hub::Hub() : server(keys, *this) {}

Hub::~Hub() { stop(); }

bool Hub::start(const ServerOptions& options, std::function<void(int)> notify) {
    notify_ = std::move(notify);
    if (!keys.load()) return false;

    std::string text;
    json::Value root;
    if (read_file(settings_path(), text, 16 * 1024) && json::parse(text, root, {3, 32})) {
        settings_.close_to_tray = root.bool_at("closeToTray").value_or(settings_.close_to_tray);
        settings_.compact_others = root.bool_at("compactOthers").value_or(settings_.compact_others);
        settings_.hotkey = root.bool_at("mixerShortcut").value_or(settings_.hotkey);
        double mods = root.number_at("mixerShortcutMods").value_or(-1), key = root.number_at("mixerShortcutKey").value_or(-1);
        if (mods >= 0 && mods <= 15 && key >= 0 && key <= 255 &&
            valid_shortcut(static_cast<unsigned>(mods), static_cast<unsigned>(key))) {
            settings_.hotkey_mods = static_cast<unsigned>(mods);
            settings_.hotkey_key = static_cast<unsigned>(key);
        }
        const char* sides[] = {"windowX", "windowY", "windowW", "windowH"};
        for (int i = 0; i < 4; i++)
            settings_.window[i] = static_cast<int>(std::clamp(root.number_at(sides[i]).value_or(0), -100000.0, 100000.0));
        settings_.window_max = root.bool_at("windowMax").value_or(false);
        settings_.share_claude = root.bool_at("shareClaude").value_or(false);
    }
    claude.set_sharing(settings_.share_claude);

    stats.start([this] {
        server.wake();
        if (notify_) notify_(Stats);
    });
    audio.start([this] {
        server.wake();
        if (notify_) notify_(Mixer);
    });
    sonar.start([this] {
        server.wake();
        if (notify_) notify_(Mixer);
    });
    claude.start([this] { server.wake(); });
    server.start(options, [this] {
        if (notify_) notify_(Link);
    });
    return true;
}

void Hub::stop() {
    server.stop();
    claude.stop();
    sonar.stop();
    audio.stop();
    stats.stop();
}

void Hub::set_ui_demand(bool mixer, bool stats_page) {
    ui_mixer_ = mixer;
    ui_stats_ = stats_page;
    apply_demand();
}

void Hub::demand_changed(const proto::Subscriptions& any) {
    net_stats_ = any.stats;
    net_procs_ = any.procs;
    net_audio_ = any.audio;
    net_levels_ = any.levels;
    net_claude_ = any.claude;
    apply_demand();
}

void Hub::apply_demand() {
    bool mixer = ui_mixer_ || net_audio_ || net_levels_;
    stats.set_demand(ui_stats_ || net_stats_, ui_stats_ || net_procs_);
    audio.set_demand(mixer, ui_mixer_ || net_levels_);
    sonar.set_demand(ui_mixer_ || net_audio_);
    claude.set_demand(net_claude_);
}

// ---------------------------------------------------------------- changes

void Hub::set_dry_run(bool on) { dry_run = on; }

void Hub::set_session(const std::string& id, std::optional<float> volume, std::optional<bool> muted) {
    if (!dry_run) audio.set_session(id, volume, muted);
}

void Hub::set_device(const std::string& id, std::optional<float> volume, std::optional<bool> muted,
                     bool make_default) {
    if (!dry_run) audio.set_device(id, volume, muted, make_default);
}

void Hub::set_sonar(const std::string& id, std::optional<float> volume, std::optional<bool> muted) {
    if (!dry_run) sonar.set_channel(id, volume, muted);
}

void Hub::set_chat_mix(float value) {
    if (!dry_run) sonar.set_chat_mix(value);
}

void Hub::toggle_mute() {
    if (!dry_run) audio.toggle_default_mute();
}

void Hub::command(const proto::SetCommand& c) {
    if (dry_run) return;
    // The parser already checked the shape. Here the id must be something this PC lists
    // right now; anything else is dropped.
    using Target = proto::SetCommand::Target;
    auto as_float = [](const std::optional<double>& v) {
        return v ? std::optional<float>(static_cast<float>(*v)) : std::nullopt;
    };
    switch (c.target) {
    case Target::Session:
        if (audio.snapshot()->session(c.id)) audio.set_session(c.id, as_float(c.volume), c.muted);
        break;
    case Target::Device:
        if (audio.snapshot()->device(c.id)) audio.set_device(c.id, as_float(c.volume), c.muted, c.make_default);
        break;
    case Target::Sonar:
        if (sonar.snapshot()->channel(c.id)) sonar.set_channel(c.id, as_float(c.volume), c.muted);
        break;
    case Target::ChatMix:
        if (sonar.snapshot()->chat_mix && c.value) sonar.set_chat_mix(static_cast<float>(*c.value));
        break;
    }
}

// ---------------------------------------------------------------- messages for a Mac

std::string Hub::info_message() {
    const SystemInfo& info = stats.info();
    json::Writer w;
    w.begin_object();
    w.field("t", "info");
    w.field("host", info.host);
    w.field("os", info.os);
    w.field("cpu", info.cpu);
    w.field("cores", info.cores);
    w.field("gpu", info.gpu);
    w.field("ram", info.ram);
    w.field("vram", info.vram);
    w.end_object();
    return w.take();
}

uint64_t Hub::stats_message(uint64_t seen, std::string& out) {
    auto s = stats.stats();
    if (!s) return seen;
    if (s->revision == seen) return seen;
    json::Writer w;
    w.begin_object();
    w.field("t", "stats");
    w.field("cpu", round_to(s->cpu, 1000));
    w.key("cores").begin_array();
    for (float core : s->cores) w.value(round_to(core, 100));
    w.end_array();
    if (s->cpu_mhz > 0) w.field("cpuMHz", std::round(s->cpu_mhz));
    if (s->gpu >= 0) w.field("gpu", round_to(s->gpu, 1000));
    if (s->gpu_temp >= 0) w.field("gpuTemp", round_to(s->gpu_temp, 10));
    if (s->gpu_mhz >= 0) w.field("gpuMHz", std::round(s->gpu_mhz));
    if (s->gpu_power >= 0) w.field("gpuPower", round_to(s->gpu_power, 10));
    if (s->gpu_fan >= 0) w.field("gpuFan", round_to(s->gpu_fan, 100));
    if (s->cpu_power >= 0) w.field("cpuPower", round_to(s->cpu_power, 10));
    if (s->sys_power >= 0) w.field("sysPower", round_to(s->sys_power, 10));
    if (s->sys_temp >= 0) w.field("sysTemp", round_to(s->sys_temp, 10));
    if (s->battery >= 0) {
        w.field("battery", round_to(s->battery, 100));
        w.field("charging", s->charging);
        if (s->battery_rate != 0) w.field("batteryRate", round_to(s->battery_rate, 10));
    }
    w.field("onAC", s->on_ac);
    if (s->vram_total > 0) {
        w.field("vramUsed", s->vram_used);
        w.field("vramTotal", s->vram_total);
    }
    w.field("ramUsed", s->ram_used);
    w.field("ramTotal", s->ram_total);
    w.field("netRx", std::round(s->net_rx));
    w.field("netTx", std::round(s->net_tx));
    if (s->disk_read >= 0) w.field("diskRead", std::round(s->disk_read));
    if (s->disk_write >= 0) w.field("diskWrite", std::round(s->disk_write));
    w.field("uptime", s->uptime);
    w.key("drives").begin_array();
    for (const auto& drive : s->drives) {
        w.begin_object();
        w.field("name", drive.name);
        w.field("used", drive.used);
        w.field("total", drive.total);
        w.end_object();
    }
    w.end_array();
    w.end_object();
    out = w.take();
    return s->revision;
}

uint64_t Hub::procs_message(uint64_t seen, std::string& out) {
    auto p = stats.procs();
    if (!p) return seen;
    if (p->revision == seen) return seen;
    json::Writer w;
    w.begin_object();
    w.field("t", "procs");
    w.key("list").begin_array();
    for (const ProcRow& row : p->rows) {
        w.begin_object();
        w.field("pid", static_cast<uint64_t>(row.pid));
        w.field("name", row.name);
        w.field("cpu", round_to(row.cpu, 10000));
        w.field("mem", row.mem);
        if (row.gpu >= 0) w.field("gpu", round_to(row.gpu, 1000));
        w.end_object();
    }
    w.end_array();
    w.end_object();
    out = w.take();
    return p->revision;
}

uint64_t Hub::mixer_revision() {
    // Never zero, and different whenever either half changed.
    return (audio.snapshot()->revision << 24) + sonar.snapshot()->revision + 1;
}

std::string Hub::audio_message(const std::function<bool(const std::string&)>& wants_icon, bool& more,
                               std::vector<std::string>& listed) {
    auto a = audio.snapshot();
    auto s = sonar.snapshot();
    size_t budget = kIconBudget;
    more = false;

    json::Writer w;
    w.begin_object();
    w.field("t", "audio");
    w.key("devices").begin_array();
    for (const AudioDevice& d : a->devices) {
        w.begin_object();
        w.field("id", d.id);
        w.field("name", d.name);
        w.field("volume", round_to(d.volume, 1000));
        w.field("muted", d.muted);
        w.field("default", d.is_default);
        w.end_object();
    }
    w.end_array();
    w.key("sessions").begin_array();
    for (const AudioSession& session : a->sessions) {
        listed.push_back(session.id);
        w.begin_object();
        w.field("id", session.id);
        w.field("dev", session.dev);
        w.field("name", session.name);
        if (session.pid) w.field("pid", static_cast<uint64_t>(session.pid));
        w.field("volume", round_to(session.volume, 1000));
        w.field("muted", session.muted);
        if (session.icon) {
            size_t encoded = (session.icon->size() + 2) / 3 * 4;
            if (encoded > budget) {
                more = true;  // it goes in the next message
            } else if (wants_icon(session.id)) {
                w.field("icon", base64_encode(*session.icon));
                budget -= encoded;
            }
        }
        w.end_object();
    }
    w.end_array();
    if (s->running) {
        w.key("sonar").begin_object();
        w.field("mode", s->mode);
        w.key("channels").begin_array();
        for (const SonarChannel& channel : s->channels) {
            w.begin_object();
            w.field("id", channel.id);
            w.field("volume", round_to(channel.volume, 1000));
            w.field("muted", channel.muted);
            w.end_object();
        }
        w.end_array();
        if (s->chat_mix) w.field("chatMix", round_to(*s->chat_mix, 1000));
        w.end_object();
    }
    w.end_object();
    return w.take();
}

bool Hub::levels_message(std::string& out) {
    AudioLevels levels = audio.levels();
    bool silent = true;
    json::Writer w;
    w.begin_object();
    w.field("t", "levels");
    w.key("s").begin_object();
    for (const auto& [id, peak] : levels.sessions) {
        silent &= peak < 0.001f;
        w.field(id, round_to(peak, 1000));
    }
    w.end_object();
    w.key("d").begin_object();
    for (const auto& [id, peak] : levels.devices) {
        silent &= peak < 0.001f;
        w.field(id, round_to(peak, 1000));
    }
    w.end_object();
    w.end_object();
    // Silence is sent once, so the meters drop to zero, and then not repeated.
    bool repeat_of_silence = silent && levels_were_silent_;
    levels_were_silent_ = silent;
    if (repeat_of_silence) return false;
    out = w.take();
    return true;
}

uint64_t Hub::claude_message(uint64_t seen, std::string& out) { return claude.message(seen, out); }

// ---------------------------------------------------------------- settings

Settings Hub::settings() const {
    std::lock_guard lock(mutex_);
    return settings_;
}

void Hub::save_settings(const Settings& settings) {
    std::lock_guard lock(mutex_);
    // The caller's copy may be older than the window's last move.
    Settings next = settings;
    std::copy(std::begin(settings_.window), std::end(settings_.window), std::begin(next.window));
    next.window_max = settings_.window_max;
    settings_ = next;
    write_settings();
    claude.set_sharing(settings_.share_claude);
}

void Hub::save_window(const int rect[4], bool maximized) {
    std::lock_guard lock(mutex_);
    if (std::equal(rect, rect + 4, std::begin(settings_.window)) && maximized == settings_.window_max) return;
    std::copy(rect, rect + 4, std::begin(settings_.window));
    settings_.window_max = maximized;
    write_settings();
}

void Hub::write_settings() {
    json::Writer w;
    w.begin_object();
    w.field("closeToTray", settings_.close_to_tray);
    w.field("compactOthers", settings_.compact_others);
    w.field("mixerShortcut", settings_.hotkey);
    w.field("mixerShortcutMods", static_cast<int>(settings_.hotkey_mods));
    w.field("mixerShortcutKey", static_cast<int>(settings_.hotkey_key));
    w.field("shareClaude", settings_.share_claude);
    if (settings_.window[2] > 0 && settings_.window[3] > 0) {
        w.field("windowX", settings_.window[0]);
        w.field("windowY", settings_.window[1]);
        w.field("windowW", settings_.window[2]);
        w.field("windowH", settings_.window[3]);
        w.field("windowMax", settings_.window_max);
    }
    w.end_object();
    write_file_atomic(settings_path(), w.str());
}

bool Hub::autostart() {
    wchar_t value[1100];
    DWORD size = sizeof value;
    return RegGetValueW(HKEY_CURRENT_USER, kRunKey, kRunValue, RRF_RT_REG_SZ, nullptr, value, &size) ==
           ERROR_SUCCESS;
}

void Hub::set_autostart(bool on) {
    if (dry_run) return;
    HKEY key = nullptr;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, kRunKey, 0, KEY_SET_VALUE, &key) != ERROR_SUCCESS) return;
    if (on) {
        std::wstring command = L"\"" + exe_path() + L"\" --tray";
        RegSetValueExW(key, kRunValue, 0, REG_SZ, reinterpret_cast<const BYTE*>(command.c_str()),
                       static_cast<DWORD>((command.size() + 1) * sizeof(wchar_t)));
    } else {
        RegDeleteValueW(key, kRunValue);
    }
    RegCloseKey(key);
}

}  // namespace hl
