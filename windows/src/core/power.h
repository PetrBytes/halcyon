// The PC's power draw, part by part. What the PC can measure (the processor package, the
// graphics card, a power supply or battery that reports its output) is used as it is; the
// rest (memory, drives, fans, the board and the power supply's own loss) is estimated from
// typical figures and marked as an estimate, so the Mac never shows a guess as a reading.
// Pure code, no Windows calls: unit tested in tests/core_tests.cpp.
#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace hl::power {

struct Inputs {
    bool laptop = false;          // has a battery
    double cpu_w = -1;            // measured processor package, or -1
    double cpu_load = 0;          // 0...1
    double gpu_w = -1;            // measured graphics card board power, or -1
    double mem_w = -1;            // measured memory power (HWiNFO), or -1
    int dimms = 0;                // memory modules fitted (SMBIOS), 0 when unknown
    double ram_gb = 0;
    std::string ram_type;         // "DDR5", "LPDDR5" ...
    struct Disk {
        std::string bus;          // "NVMe", "SATA", "USB" ...
        bool ssd = true;
        double active = 0;        // 0...1
    };
    std::vector<Disk> disks;
    std::vector<double> fan_rpm;  // case and CPU fans (not the graphics card's), when known
    bool fans_known = false;      // a sensor reader listed the fans
    /// A reading of the whole system, or -1: what a power supply reports it takes from the
    /// wall ("psu"), the battery's discharge ("battery"), or the platform meter ("psys").
    double measured_total = -1;
    std::string measured_source;
};

struct Part {
    std::string name;   // "CPU", "Memory" ...
    std::string kind;   // cpu gpu mem disk fan board psu rest
    double watts = 0;
    bool estimate = false;
};

struct Breakdown {
    std::vector<Part> parts;
    double total = 0;
    bool estimate = false;     // the total contains an estimate
    std::string source;        // "psu", "battery", "psys" or "parts"
};

Breakdown estimate(const Inputs& in);

/// Energy used since a start (boot, wake, or when Halcyon Link started), from power samples.
class Energy {
public:
    /// Starts counting again. `since` is Unix seconds; `from` is "boot", "wake" or "start".
    void reset(int64_t since, std::string from);
    /// One sample: the watts now, and a steady clock in milliseconds. A gap longer than
    /// `max_gap_ms` (the PC slept, or sampling paused) counts only `max_gap_ms`.
    void add(double watts, bool estimate, uint64_t clock_ms, uint64_t max_gap_ms = 30'000);

    double wh() const { return wh_; }
    double peak() const { return peak_; }
    int64_t since() const { return since_; }
    const std::string& from() const { return from_; }
    bool estimate() const { return estimate_; }

private:
    double wh_ = 0, peak_ = 0, last_w_ = -1;
    uint64_t last_ms_ = 0;
    int64_t since_ = 0;
    std::string from_ = "start";
    bool estimate_ = false;
};

}  // namespace hl::power
