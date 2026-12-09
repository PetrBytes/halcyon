// System statistics: CPU, GPU, memory, network, disks and processes.
//
// Sampling only runs while someone is looking (the System page, or a Mac that subscribed),
// so an idle tray app costs nothing.
#pragma once

#include <atomic>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "../core/power.h"
#include "sensors.h"

namespace hl {

struct SystemInfo {
    std::string host, os, cpu, gpu;
    int cores = 0;  // logical
    uint64_t ram = 0, vram = 0;
    double base_mhz = 0;
    HardwareFacts hw;
};

/// A negative value means "this PC can't tell".
struct StatsSnapshot {
    struct Drive {
        std::string name;
        uint64_t used = 0, total = 0;
    };

    uint64_t revision = 0;
    double cpu = 0;
    std::vector<float> cores;
    double cpu_mhz = -1;
    double gpu = -1, gpu_temp = -1, gpu_mhz = -1, gpu_power = -1, gpu_fan = -1;
    uint64_t vram_used = 0, vram_total = 0;
    uint64_t ram_used = 0, ram_total = 0;
    double net_rx = 0, net_tx = 0;
    double disk_read = -1, disk_write = -1;
    uint64_t uptime = 0;
    std::vector<Drive> drives;
    // Power and temperature, where Windows exposes them (best effort, no drivers needed).
    double cpu_power = -1;   // W, the processor package (Energy Meter, RAPL)
    double sys_power = -1;   // W, the whole system (Energy Meter PSYS or Power Meter)
    double sys_temp = -1;    // °C, the hottest ACPI thermal zone
    double battery = -1;     // 0...1, -1 without a battery
    bool charging = false, on_ac = true;
    double battery_rate = 0; // W, negative while discharging

    // In depth: what the session's detail pages show.
    double cpu_temp = -1;                     // °C, from HWiNFO when it shares
    std::vector<Sensor> temps, fans;          // every temperature (°C) and fan (RPM) known
    uint32_t processes = 0, threads = 0, handles = 0;
    uint64_t commit = 0, commit_limit = 0, cached = 0, paged_pool = 0, nonpaged_pool = 0;
    double gpu_mem_mhz = -1, gpu_mem_busy = -1, gpu_encoder = -1, gpu_decoder = -1, gpu_power_limit = -1;
    struct DiskIO {
        int index = 0;
        std::string letters;  // "C: D:"
        double read = 0, write = 0, active = 0;
        double temp = -1;
    };
    std::vector<DiskIO> disks;
    struct NetIO {
        std::string name;     // the adapter's name in Windows ("Wi-Fi", "Ethernet")
        char kind = 'o';      // w Wi-Fi, e Ethernet, o other
        double rx = 0, tx = 0;
        uint64_t speed = 0;   // bits per second
        std::string ip;       // its private IPv4 address
    };
    std::vector<NetIO> nets;

    // Every part's power, measured or estimated (src/core/power.h), and the energy used since
    // the PC started or woke. Counted every 10 seconds even while nobody watches.
    power::Breakdown power;
    struct Energy {
        double wh = -1, peak = 0;
        int64_t since = 0;       // Unix seconds
        std::string from;        // "boot", "wake" or "start" (when Halcyon Link started)
        bool estimate = false;
    } energy;
};

/// One row per program: every process with the same executable name is added together.
struct ProcRow {
    uint32_t pid = 0;  // the largest process of the group
    std::string name;  // executable name only, never a path
    double cpu = 0;    // 0...1 of the whole machine
    uint64_t mem = 0;
    double gpu = -1;
    int count = 1;
};

struct ProcsSnapshot {
    uint64_t revision = 0;
    std::vector<ProcRow> rows;
};

class StatsEngine {
public:
    StatsEngine();
    ~StatsEngine();

    void start(std::function<void()> on_change);
    void stop();
    void set_demand(bool stats, bool procs);
    /// Seconds between samples: the most eager watcher's `every` (1 for the app's own window).
    void set_interval(int seconds);

    const SystemInfo& info() const { return info_; }
    std::shared_ptr<const StatsSnapshot> stats() const;
    std::shared_ptr<const ProcsSnapshot> procs() const;

private:
    struct Impl;
    void run();

    SystemInfo info_;
    std::unique_ptr<Impl> impl_;
    std::thread thread_;
    std::atomic<bool> stopping_{false};
    std::atomic<bool> want_stats_{false}, want_procs_{false};
    std::atomic<int> interval_{1};
    std::function<void()> on_change_;
    mutable std::mutex mutex_;
    std::shared_ptr<const StatsSnapshot> stats_;
    std::shared_ptr<const ProcsSnapshot> procs_;
};

}  // namespace hl
