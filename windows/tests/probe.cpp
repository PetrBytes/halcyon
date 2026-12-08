// A diagnostic that prints what the samplers see on this PC. Changes nothing.
//   probe.exe            stats, processes, sensors and the game in front, once
#include <windows.h>

#include <cstdio>

#include "../src/win/game.h"
#include "../src/win/stats.h"

int main() {
    using namespace hl;
    StatsEngine stats;
    GameEngine game;
    stats.start(nullptr);
    game.start(nullptr);
    stats.set_demand(true, true);
    game.set_demand(true);
    Sleep(3200);

    const SystemInfo& info = stats.info();
    std::printf("host %s | %s | %s (%d threads) | %s | ram %.1f GiB | vram %.1f GiB\n", info.host.c_str(),
                info.os.c_str(), info.cpu.c_str(), info.cores, info.gpu.c_str(), double(info.ram) / (1 << 30),
                double(info.vram) / (1 << 30));
    if (auto s = stats.stats()) {
        std::printf("cpu %.1f%% %.0f MHz | gpu %.1f%% %.0f C %.0f W fan %.0f%% %.0f MHz | vram %.2f/%.2f GiB\n",
                    s->cpu * 100, s->cpu_mhz, s->gpu * 100, s->gpu_temp, s->gpu_power, s->gpu_fan * 100, s->gpu_mhz,
                    double(s->vram_used) / (1 << 30), double(s->vram_total) / (1 << 30));
        std::printf("ram %.1f/%.1f GiB | net rx %.0f tx %.0f B/s | disk r %.0f w %.0f B/s | up %llu s | cores",
                    double(s->ram_used) / (1 << 30), double(s->ram_total) / (1 << 30), s->net_rx, s->net_tx,
                    s->disk_read, s->disk_write, static_cast<unsigned long long>(s->uptime));
        for (float c : s->cores) std::printf(" %.0f", c * 100);
        std::printf("\n");
        for (auto& d : s->drives)
            std::printf("  drive %s %.0f/%.0f GiB\n", d.name.c_str(), double(d.used) / (1 << 30),
                        double(d.total) / (1 << 30));
    } else {
        std::printf("no stats\n");
    }
    if (auto p = stats.procs()) {
        std::printf("%zu programs; top:\n", p->rows.size());
        for (size_t i = 0; i < p->rows.size() && i < 8; i++) {
            auto& r = p->rows[i];
            std::printf("  %-28s x%-3d cpu %5.1f%% mem %7.1f MiB gpu %5.1f%%\n", r.name.c_str(), r.count, r.cpu * 100,
                        double(r.mem) / (1 << 20), r.gpu * 100);
        }
    } else {
        std::printf("no procs\n");
    }
    if (auto s = stats.stats()) {
        std::printf("procs %u threads %u handles %u | commit %.1f/%.1f GiB\n", s->processes, s->threads, s->handles,
                    double(s->commit) / (1 << 30), double(s->commit_limit) / (1 << 30));
        for (auto& t : s->temps) std::printf("  temp [%c] %s %.1f C\n", t.kind, t.name.c_str(), t.value);
        for (auto& f : s->fans) std::printf("  fan %s %.0f rpm\n", f.name.c_str(), f.value);
        for (auto& d : s->disks)
            std::printf("  disk %d (%s) r %.0f w %.0f active %.0f%% temp %.0f\n", d.index, d.letters.c_str(), d.read,
                        d.write, d.active * 100, d.temp);
        for (auto& n : s->nets)
            std::printf("  net %s [%c] rx %.0f tx %.0f speed %llu ip %s\n", n.name.c_str(), n.kind, n.rx, n.tx,
                        static_cast<unsigned long long>(n.speed), n.ip.c_str());
    }
    for (auto& d : info.hw.disks)
        std::printf("  disk %d: %s (%s%s) %.0f GB\n", d.index, d.model.c_str(), d.bus.c_str(), d.ssd ? ", SSD" : "",
                    double(d.size) / 1e9);
    std::printf("cores %d sockets %d L1 %llu L2 %llu L3 %llu virt %d | ram %s %s %d MT/s, %d of %d slots\n",
                info.hw.physical_cores, info.hw.sockets, static_cast<unsigned long long>(info.hw.l1),
                static_cast<unsigned long long>(info.hw.l2), static_cast<unsigned long long>(info.hw.l3),
                info.hw.virtualization, info.hw.ram_type.c_str(), info.hw.ram_form.c_str(), info.hw.ram_speed,
                info.hw.ram_slots_used, info.hw.ram_slots);
    auto g = game.snapshot();
    std::printf("frames: state %d, allowed %d, game %s fps %.0f\n", static_cast<int>(g->state), GameEngine::allowed(),
                g->name.c_str(), g->fps);
    return 0;
}
