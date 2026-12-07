// A diagnostic that prints what the samplers see on this PC. Changes nothing.
//   probe.exe            stats, processes, mixer and Sonar once
#include <windows.h>

#include <cstdio>

#include "../src/win/audio.h"
#include "../src/win/sonar.h"
#include "../src/win/stats.h"

int main() {
    using namespace hl;
    StatsEngine stats;
    AudioEngine audio;
    SonarEngine sonar;
    stats.start(nullptr);
    audio.start(nullptr);
    sonar.start(nullptr);
    stats.set_demand(true, true);
    audio.set_demand(true, true);
    sonar.set_demand(true);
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
    auto a = audio.snapshot();
    AudioLevels levels = audio.levels();
    std::printf("mixer rev %llu: %zu devices, %zu sessions, %zu+%zu levels\n",
                static_cast<unsigned long long>(a->revision), a->devices.size(), a->sessions.size(),
                levels.devices.size(), levels.sessions.size());
    for (auto& d : a->devices)
        std::printf("  [%s] %s vol %.2f%s%s\n", d.id.c_str(), d.name.c_str(), d.volume, d.muted ? " muted" : "",
                    d.is_default ? " (default)" : "");
    for (auto& s : a->sessions)
        std::printf("  (%s on %s) %s pid %u vol %.2f%s%s icon %zu B\n", s.id.c_str(), s.dev.c_str(), s.name.c_str(),
                    s.pid, s.volume, s.muted ? " muted" : "", s.active ? " active" : "", s.icon ? s.icon->size() : 0);
    auto so = sonar.snapshot();
    std::printf("sonar running %d mode %s chatmix %s\n", so->running, so->mode.c_str(),
                so->chat_mix ? "yes" : "no");
    for (auto& c : so->channels) std::printf("  %s vol %.2f%s\n", c.id.c_str(), c.volume, c.muted ? " muted" : "");
    return 0;
}
