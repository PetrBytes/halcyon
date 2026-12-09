#include "hub.h"

#include <windows.h>

#include <algorithm>
#include <cmath>
#include <iterator>

#include "../core/json.h"
#include "../win/util.h"

namespace hl {

namespace {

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
        const char* sides[] = {"windowX", "windowY", "windowW", "windowH"};
        for (int i = 0; i < 4; i++)
            settings_.window[i] = static_cast<int>(std::clamp(root.number_at(sides[i]).value_or(0), -100000.0, 100000.0));
        settings_.window_max = root.bool_at("windowMax").value_or(false);
        settings_.share_claude = root.bool_at("shareClaude").value_or(false);
    }
    claude.set_sharing(settings_.share_claude);
    refresh_autostart();

    stats.start([this] {
        server.wake();
        if (notify_) notify_(Stats);
    });
    game.start([this] {
        server.wake();
        if (notify_) notify_(Game);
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
    game.stop();
    stats.stop();
}

void Hub::set_ui_demand(bool stats_page) {
    ui_stats_ = stats_page;
    apply_demand();
}

void Hub::demand_changed(const proto::Subscriptions& any) {
    net_stats_ = any.stats;
    net_procs_ = any.procs;
    net_claude_ = any.claude;
    net_game_ = any.game;
    net_every_ = any.every;
    apply_demand();
}

void Hub::apply_demand() {
    stats.set_interval(ui_stats_ ? 1 : net_every_.load());
    stats.set_demand(ui_stats_ || net_stats_, ui_stats_ || net_procs_);
    claude.set_demand(net_claude_);
    game.set_demand(net_game_);
}

// ---------------------------------------------------------------- changes

void Hub::set_dry_run(bool on) { dry_run = on; }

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
    const HardwareFacts& hw = info.hw;
    if (info.base_mhz > 0) w.field("cpuBaseMHz", info.base_mhz);
    if (hw.physical_cores > 0) w.field("physicalCores", hw.physical_cores);
    if (hw.sockets > 0) w.field("sockets", hw.sockets);
    if (hw.l1) w.field("l1", hw.l1);
    if (hw.l2) w.field("l2", hw.l2);
    if (hw.l3) w.field("l3", hw.l3);
    w.field("virtualization", hw.virtualization);
    if (hw.ram_speed > 0) w.field("ramSpeed", hw.ram_speed);
    if (!hw.ram_type.empty()) w.field("ramType", hw.ram_type);
    if (!hw.ram_form.empty()) w.field("ramForm", hw.ram_form);
    if (hw.ram_slots > 0) {
        w.field("ramSlots", hw.ram_slots);
        w.field("ramSlotsUsed", hw.ram_slots_used);
    }
    w.key("disks").begin_array();
    for (const auto& d : hw.disks) {
        w.begin_object();
        w.field("i", d.index);
        if (!d.model.empty()) w.field("model", d.model);
        if (!d.bus.empty()) w.field("bus", d.bus);
        w.field("ssd", d.ssd);
        if (d.size) w.field("size", d.size);
        w.end_object();
    }
    w.end_array();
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
    if (s->cpu_temp >= 0) w.field("cpuTemp", round_to(s->cpu_temp, 10));
    if (s->processes) {
        w.field("processes", static_cast<uint64_t>(s->processes));
        w.field("threads", static_cast<uint64_t>(s->threads));
        w.field("handles", static_cast<uint64_t>(s->handles));
    }
    if (s->commit_limit) {
        w.field("commit", s->commit);
        w.field("commitLimit", s->commit_limit);
        w.field("cached", s->cached);
        w.field("pagedPool", s->paged_pool);
        w.field("nonpagedPool", s->nonpaged_pool);
    }
    if (s->gpu_mem_mhz >= 0) w.field("gpuMemMHz", std::round(s->gpu_mem_mhz));
    if (s->gpu_mem_busy >= 0) w.field("gpuMemBusy", round_to(s->gpu_mem_busy, 100));
    if (s->gpu_encoder >= 0) w.field("gpuEnc", round_to(s->gpu_encoder, 100));
    if (s->gpu_decoder >= 0) w.field("gpuDec", round_to(s->gpu_decoder, 100));
    if (s->gpu_power_limit >= 0) w.field("gpuPowerLimit", std::round(s->gpu_power_limit));
    // Sensors as short objects: n name, k kind (c cpu, g gpu, d disk, b board, o other), v value.
    auto sensors = [&](const char* key, const std::vector<Sensor>& list, double steps) {
        if (list.empty()) return;
        w.key(key).begin_array();
        for (const Sensor& x : list) {
            w.begin_object();
            w.field("n", x.name);
            w.field("k", std::string(1, x.kind));
            w.field("v", round_to(x.value, steps));
            w.end_object();
        }
        w.end_array();
    };
    sensors("temps", s->temps, 10);
    sensors("fans", s->fans, 1);
    // Every part's power: n name, k kind, w watts, e estimated (docs/PC_LINK.md).
    if (!s->power.parts.empty()) {
        w.key("power").begin_object();
        w.field("total", round_to(s->power.total, 10));
        w.field("est", s->power.estimate);
        w.field("src", s->power.source);
        w.key("parts").begin_array();
        for (const auto& part : s->power.parts) {
            w.begin_object();
            w.field("n", part.name);
            w.field("k", part.kind);
            w.field("w", round_to(part.watts, 10));
            if (part.estimate) w.field("e", true);
            w.end_object();
        }
        w.end_array();
        w.end_object();
    }
    if (s->energy.wh >= 0) {
        w.key("energy").begin_object();
        w.field("wh", round_to(s->energy.wh, 100));
        w.field("peak", round_to(s->energy.peak, 10));
        w.field("since", s->energy.since);
        w.field("from", s->energy.from);
        w.field("est", s->energy.estimate);
        w.end_object();
    }
    if (!s->disks.empty()) {
        w.key("disks").begin_array();
        for (const auto& d : s->disks) {
            w.begin_object();
            w.field("i", d.index);
            if (!d.letters.empty()) w.field("letters", d.letters);
            w.field("r", std::round(d.read));
            w.field("w", std::round(d.write));
            w.field("a", round_to(d.active, 1000));
            if (d.temp >= 0) w.field("temp", round_to(d.temp, 10));
            w.end_object();
        }
        w.end_array();
    }
    if (!s->nets.empty()) {
        w.key("nets").begin_array();
        for (const auto& n : s->nets) {
            w.begin_object();
            w.field("name", n.name);
            w.field("kind", std::string(1, n.kind));
            w.field("rx", std::round(n.rx));
            w.field("tx", std::round(n.tx));
            if (n.speed) w.field("speed", n.speed);
            if (!n.ip.empty()) w.field("ip", n.ip);
            w.end_object();
        }
        w.end_array();
    }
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

uint64_t Hub::claude_message(uint64_t seen, std::string& out) { return claude.message(seen, out); }

uint64_t Hub::game_message(uint64_t seen, std::string& out) {
    auto g = game.snapshot();
    if (g->revision == seen) return seen;
    using State = GameSnapshot::State;
    json::Writer w;
    w.begin_object();
    w.field("t", "game");
    const char* state = "off";
    switch (g->state) {
    case State::Off: state = "off"; break;
    case State::Denied: state = "denied"; break;
    case State::Failed: state = "failed"; break;
    case State::Idle: state = "idle"; break;
    case State::Playing: state = "playing"; break;
    }
    w.field("state", state);
    if (g->state == State::Playing) {
        w.field("name", g->name);
        w.field("exe", g->exe);
        w.field("pid", static_cast<uint64_t>(g->pid));
        w.field("api", g->api);
        w.field("fps", round_to(g->fps, 10));
        w.field("avg", round_to(g->avg, 10));
        w.field("low1", round_to(g->low1, 10));
        w.field("low01", round_to(g->low01, 10));
        w.field("ft", round_to(g->frame_ms, 100));
        w.field("ftMax", round_to(g->frame_max, 100));
        w.field("stutters", g->stutters);
        w.field("frames", g->frames);
        if (g->started > 0) w.field("since", g->started);
    }
    if (!g->last.name.empty()) {
        w.key("last").begin_object();
        w.field("name", g->last.name);
        if (g->last.started > 0) w.field("since", g->last.started);
        w.field("until", g->last.ended);
        w.field("avg", round_to(g->last.avg, 10));
        w.field("low1", round_to(g->last.low1, 10));
        w.end_object();
    }
    w.end_object();
    out = w.take();
    return g->revision;
}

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

/// Each version's download has its own file name (HalcyonLink-0.3.0-windows-x64.exe), so
/// "Start with Windows" would keep starting the old one after an update: point it at this one.
void Hub::refresh_autostart() {
    if (dry_run) return;
    wchar_t value[1100];
    DWORD size = sizeof value;
    if (RegGetValueW(HKEY_CURRENT_USER, kRunKey, kRunValue, RRF_RT_REG_SZ, nullptr, value, &size) != ERROR_SUCCESS)
        return;
    std::wstring want = L"\"" + exe_path() + L"\" --tray";
    if (_wcsicmp(value, want.c_str()) != 0) set_autostart(true);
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
