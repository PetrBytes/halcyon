#include "power.h"

#include <algorithm>
#include <cmath>

namespace hl::power {

namespace {

bool starts_with(const std::string& s, const char* prefix) { return s.rfind(prefix, 0) == 0; }

/// What a power supply loses as heat, by how hard it works (typical 80 Plus Gold curve).
double psu_efficiency(double dc) {
    if (dc < 60) return 0.80;
    if (dc < 150) return 0.87;
    if (dc < 400) return 0.90;
    return 0.89;
}

double memory_watts(const Inputs& in) {
    if (starts_with(in.ram_type, "LPDDR")) return 1.0;  // soldered, low power, all together
    int modules = in.dimms > 0 ? in.dimms : std::max(1, static_cast<int>(std::lround(in.ram_gb / 16.0)));
    double each = in.ram_type == "DDR5" ? 2.5 : (in.laptop ? 1.0 : 2.0);
    return modules * each;
}

double disk_watts(const Inputs::Disk& d, bool laptop) {
    double a = std::clamp(d.active, 0.0, 1.0);
    if (d.bus == "NVMe") return laptop ? 0.3 + 3.0 * a : 1.0 + 5.0 * a;
    if (!d.ssd) return 4.5 + 2.5 * a;            // a spinning drive
    return 0.4 + 2.0 * a;                        // a SATA SSD
}

bool counts(const Inputs::Disk& d) {
    // Logical or external disks draw nothing of their own here (or are powered elsewhere).
    return !(d.bus == "USB" || d.bus == "Virtual" || d.bus == "Storage Spaces" || d.bus == "RAID" || d.bus == "SD");
}

double fan_watts(double rpm) {
    if (!(rpm > 0)) return 0;
    double f = rpm / 1800.0;
    return std::min(6.0, 0.3 + 2.2 * f * f * f);  // a fan's power grows with the cube of its speed
}

}  // namespace

Breakdown estimate(const Inputs& in) {
    Breakdown out;
    const bool cpu_measured = in.cpu_w >= 0;
    const double cpu = cpu_measured ? in.cpu_w
                                    : (in.laptop ? 3.0 + 22.0 * std::clamp(in.cpu_load, 0.0, 1.0)
                                                 : 12.0 + 53.0 * std::clamp(in.cpu_load, 0.0, 1.0));
    const double gpu = in.gpu_w;

    // A reading of the whole system wins: what it can't split is "everything else".
    if (in.measured_total > 0 && in.measured_total + 0.5 >= (cpu_measured ? cpu : 0) + std::max(gpu, 0.0)) {
        out.source = in.measured_source.empty() ? "psys" : in.measured_source;
        out.total = in.measured_total;
        double known = 0;
        if (cpu_measured) {
            out.parts.push_back({"CPU", "cpu", cpu, false});
            known += cpu;
        }
        if (gpu >= 0) {
            out.parts.push_back({"GPU", "gpu", gpu, false});
            known += gpu;
        }
        out.parts.push_back({"Everything else", "rest", std::max(0.0, in.measured_total - known), false});
        return out;
    }

    out.source = "parts";
    out.parts.push_back({"CPU", "cpu", cpu, !cpu_measured});
    if (gpu >= 0) out.parts.push_back({"GPU", "gpu", gpu, false});
    out.parts.push_back({"Memory", "mem", in.mem_w >= 0 ? in.mem_w : memory_watts(in), in.mem_w < 0});

    double drives = 0;
    bool any_drive = false;
    for (const auto& d : in.disks) {
        if (!counts(d)) continue;
        drives += disk_watts(d, in.laptop);
        any_drive = true;
    }
    if (any_drive) out.parts.push_back({"Drives", "disk", drives, true});

    double fans = 0;
    if (in.fans_known) {
        for (double rpm : in.fan_rpm) fans += fan_watts(rpm);
    } else {
        fans = in.laptop ? 1.0 : 3.0;  // a typical case: three fans at a quiet speed
    }
    if (fans > 0) out.parts.push_back({"Fans", "fan", fans, true});

    out.parts.push_back({in.laptop ? "Board, screen and the rest" : "Motherboard, chipset and USB", "board",
                         in.laptop ? 7.0 : 20.0, true});

    double dc = 0;
    for (const auto& p : out.parts) dc += p.watts;
    if (!in.laptop) {
        double loss = dc / psu_efficiency(dc) - dc;
        out.parts.push_back({"Power supply loss", "psu", loss, true});
        dc += loss;
    }
    out.total = dc;
    out.estimate = std::any_of(out.parts.begin(), out.parts.end(), [](const Part& p) { return p.estimate; });
    return out;
}

void Energy::reset(int64_t since, std::string from) {
    wh_ = 0;
    peak_ = 0;
    last_w_ = -1;
    last_ms_ = 0;
    since_ = since;
    from_ = std::move(from);
    estimate_ = false;
}

void Energy::add(double watts, bool estimate, uint64_t clock_ms, uint64_t max_gap_ms) {
    if (!(watts >= 0) || watts > 5000) return;
    if (last_w_ >= 0 && clock_ms > last_ms_) {
        uint64_t dt = std::min(clock_ms - last_ms_, max_gap_ms);
        wh_ += (last_w_ + watts) / 2 * static_cast<double>(dt) / 3'600'000.0;  // trapezoids
    }
    last_w_ = watts;
    last_ms_ = clock_ms;
    peak_ = std::max(peak_, watts);
    estimate_ = estimate_ || estimate;
}

}  // namespace hl::power
