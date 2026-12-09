// Tests for the power breakdown and the energy counter (src/core/power.cpp). Linked into core_tests.
#include <cmath>

#include "../src/core/power.h"
#include "test.h"

using namespace hl;

namespace {

double sum(const power::Breakdown& b) {
    double s = 0;
    for (const auto& p : b.parts) s += p.watts;
    return s;
}

const power::Part* find(const power::Breakdown& b, const char* kind) {
    for (const auto& p : b.parts)
        if (p.kind == kind) return &p;
    return nullptr;
}

}  // namespace

TEST(power_desktop_adds_every_part) {
    power::Inputs in;
    in.cpu_w = 32;
    in.gpu_w = 58;
    in.dimms = 2;
    in.ram_type = "DDR5";
    in.disks = {{"NVMe", true, 0.0}, {"SATA", true, 0.0}, {"USB", true, 0.5}};
    auto b = power::estimate(in);
    CHECK(b.source == "parts");
    CHECK(b.estimate);
    CHECK(find(b, "cpu") && !find(b, "cpu")->estimate && find(b, "cpu")->watts == 32);
    CHECK(find(b, "gpu") && find(b, "gpu")->watts == 58);
    CHECK(find(b, "mem") && find(b, "mem")->estimate && find(b, "mem")->watts == 5);
    CHECK(find(b, "disk") && find(b, "disk")->watts > 1.3 && find(b, "disk")->watts < 1.5);  // USB not counted
    CHECK(find(b, "fan") && find(b, "board") && find(b, "psu"));
    CHECK(b.total > 32 + 58 + 20);
    CHECK(std::abs(b.total - sum(b)) < 1e-9);
}

TEST(power_fans_follow_their_speed) {
    power::Inputs in;
    in.cpu_w = 20;
    in.fans_known = true;
    in.fan_rpm = {0, 900};
    double slow = find(power::estimate(in), "fan")->watts;
    in.fan_rpm = {0, 1800};
    double fast = find(power::estimate(in), "fan")->watts;
    CHECK(slow > 0.3 && slow < fast);
    in.fan_rpm = {0};
    CHECK(find(power::estimate(in), "fan") == nullptr);  // every fan stopped
}

TEST(power_measured_total_wins) {
    power::Inputs in;
    in.cpu_w = 30;
    in.gpu_w = 50;
    in.measured_total = 140;
    in.measured_source = "psu";
    auto b = power::estimate(in);
    CHECK(b.source == "psu");
    CHECK(!b.estimate);
    CHECK(b.total == 140);
    CHECK(find(b, "rest") && find(b, "rest")->watts == 60);
    // A total smaller than its own parts is a meter we don't understand: estimate instead.
    in.measured_total = 40;
    CHECK(power::estimate(in).source == "parts");
}

TEST(power_laptop_has_no_supply_loss) {
    power::Inputs in;
    in.laptop = true;
    in.cpu_load = 0.5;
    in.ram_type = "LPDDR5";
    auto b = power::estimate(in);
    CHECK(find(b, "psu") == nullptr);
    CHECK(find(b, "cpu")->estimate);
    CHECK(find(b, "mem")->watts == 1.0);
}

TEST(energy_integrates_and_caps_gaps) {
    power::Energy e;
    e.reset(1000, "boot");
    e.add(100, false, 0);
    e.add(100, false, 3'600'000);  // an hour, but a gap: only 30 s count
    CHECK(std::abs(e.wh() - 100.0 * 30 / 3600) < 1e-9);
    e.add(200, true, 3'610'000);   // 10 s ramp from 100 to 200 W
    CHECK(std::abs(e.wh() - (100.0 * 30 + 150.0 * 10) / 3600) < 1e-9);
    CHECK(e.peak() == 200);
    CHECK(e.estimate());
    CHECK(e.from() == "boot" && e.since() == 1000);
    e.reset(2000, "wake");
    CHECK(e.wh() == 0 && e.peak() == 0 && !e.estimate());
}
