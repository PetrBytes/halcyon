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

namespace hl {

struct SystemInfo {
    std::string host, os, cpu, gpu;
    int cores = 0;  // logical
    uint64_t ram = 0, vram = 0;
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
    std::function<void()> on_change_;
    mutable std::mutex mutex_;
    std::shared_ptr<const StatsSnapshot> stats_;
    std::shared_ptr<const ProcsSnapshot> procs_;
};

}  // namespace hl
