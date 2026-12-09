#include <winsock2.h>
#include <ws2tcpip.h>

#include <windows.h>

#include <dxgi.h>
#include <iphlpapi.h>
#include <netioapi.h>
#include <pdh.h>
#include <pdhmsg.h>
#include <powerbase.h>
#include <psapi.h>
#include <winternl.h>

#include <algorithm>
#include <cwchar>
#include <cwctype>
#include <unordered_map>

#include "stats.h"
#include "util.h"

namespace hl {

namespace {

// ---------------------------------------------------------------- native structures

struct CpuTimes {  // SYSTEM_PROCESSOR_PERFORMANCE_INFORMATION
    LARGE_INTEGER idle, kernel, user, dpc, interrupt;
    ULONG interrupts;
};

struct ProcessInfo {  // the start of SYSTEM_PROCESS_INFORMATION
    ULONG next_entry;
    ULONG threads;
    LARGE_INTEGER private_working_set;
    ULONG hard_faults;
    ULONG threads_high;
    ULONGLONG cycle_time;
    LARGE_INTEGER create_time;
    LARGE_INTEGER user_time;
    LARGE_INTEGER kernel_time;
    UNICODE_STRING image_name;
    LONG base_priority;
    HANDLE pid;
    HANDLE parent_pid;
};

constexpr ULONG kProcessorPerformance = 8;  // SystemProcessorPerformanceInformation
constexpr ULONG kProcessInformation = 5;    // SystemProcessInformation
constexpr NTSTATUS kLengthMismatch = static_cast<NTSTATUS>(0xC0000004);

std::string registry_text(HKEY root, const wchar_t* key, const wchar_t* value) {
    wchar_t buffer[256];
    DWORD size = sizeof buffer;
    if (RegGetValueW(root, key, value, RRF_RT_REG_SZ, nullptr, buffer, &size) != ERROR_SUCCESS) return {};
    std::wstring text(buffer);
    while (!text.empty() && text.back() == L' ') text.pop_back();
    size_t start = text.find_first_not_of(L' ');
    return narrow(start == std::wstring::npos ? L"" : text.substr(start));
}

DWORD registry_number(HKEY root, const wchar_t* key, const wchar_t* value) {
    DWORD number = 0, size = sizeof number;
    RegGetValueW(root, key, value, RRF_RT_REG_DWORD, nullptr, &number, &size);
    return number;
}

// ---------------------------------------------------------------- NVIDIA (optional)

struct NvUtilization {
    unsigned gpu, memory;
};
struct NvMemory {
    unsigned long long total, free, used;
};

/// NVML ships with the NVIDIA driver. It is loaded from System32 only, and every call is
/// optional: a missing function just means that reading is reported as unavailable.
class Nvml {
public:
    ~Nvml() { unload(); }

    /// The library takes tens of megabytes once it is started, so it is only loaded while
    /// someone is looking at the figures.
    void unload() {
        if (shutdown_ && ready_) shutdown_();
        if (dll_) FreeLibrary(dll_);
        dll_ = nullptr;
        ready_ = false;
        device_ = nullptr;
        shutdown_ = nullptr;
        utilization_ = nullptr;
        temperature_ = nullptr;
        memory_ = nullptr;
        power_ = nullptr;
        fan_ = nullptr;
        clock_ = nullptr;
        encoder_ = decoder_ = nullptr;
        limit_ = nullptr;
    }

    bool load() {
        if (dll_) return present();
        dll_ = LoadLibraryExW(L"nvml.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
        if (!dll_) return false;
        auto init = get<int (*)()>("nvmlInit_v2");
        auto handle = get<int (*)(unsigned, void**)>("nvmlDeviceGetHandleByIndex_v2");
        shutdown_ = get<int (*)()>("nvmlShutdown");
        if (!init || !handle || init() != 0) return false;
        ready_ = true;
        if (handle(0, &device_) != 0) return false;
        utilization_ = get<decltype(utilization_)>("nvmlDeviceGetUtilizationRates");
        temperature_ = get<decltype(temperature_)>("nvmlDeviceGetTemperature");
        memory_ = get<decltype(memory_)>("nvmlDeviceGetMemoryInfo");
        power_ = get<decltype(power_)>("nvmlDeviceGetPowerUsage");
        fan_ = get<decltype(fan_)>("nvmlDeviceGetFanSpeed");
        clock_ = get<decltype(clock_)>("nvmlDeviceGetClockInfo");
        encoder_ = get<decltype(encoder_)>("nvmlDeviceGetEncoderUtilization");
        decoder_ = get<decltype(decoder_)>("nvmlDeviceGetDecoderUtilization");
        limit_ = get<decltype(limit_)>("nvmlDeviceGetEnforcedPowerLimit");
        return true;
    }

    bool present() const { return device_ != nullptr; }

    void read(StatsSnapshot& s) const {
        if (!device_) return;
        NvUtilization u{};
        if (utilization_ && utilization_(device_, &u) == 0) {
            s.gpu = std::min(1.0, u.gpu / 100.0);
            s.gpu_mem_busy = std::min(1.0, u.memory / 100.0);
        }
        unsigned value = 0;
        if (temperature_ && temperature_(device_, 0, &value) == 0) s.gpu_temp = value;
        if (power_ && power_(device_, &value) == 0) s.gpu_power = value / 1000.0;
        if (fan_ && fan_(device_, &value) == 0) s.gpu_fan = std::min(1.0, value / 100.0);
        if (clock_ && clock_(device_, 0, &value) == 0) s.gpu_mhz = value;
        if (clock_ && clock_(device_, 2, &value) == 0) s.gpu_mem_mhz = value;
        unsigned period = 0;
        if (encoder_ && encoder_(device_, &value, &period) == 0) s.gpu_encoder = std::min(1.0, value / 100.0);
        if (decoder_ && decoder_(device_, &value, &period) == 0) s.gpu_decoder = std::min(1.0, value / 100.0);
        if (limit_ && limit_(device_, &value) == 0 && value > 0) s.gpu_power_limit = value / 1000.0;
        NvMemory m{};
        if (memory_ && memory_(device_, &m) == 0) {
            s.vram_used = m.used;
            s.vram_total = m.total;
        }
    }

private:
    template <typename F>
    F get(const char* name) const {
        return reinterpret_cast<F>(reinterpret_cast<void*>(GetProcAddress(dll_, name)));
    }

    HMODULE dll_ = nullptr;
    bool ready_ = false;
    void* device_ = nullptr;
    int (*shutdown_)() = nullptr;
    int (*utilization_)(void*, NvUtilization*) = nullptr;
    int (*temperature_)(void*, int, unsigned*) = nullptr;
    int (*memory_)(void*, NvMemory*) = nullptr;
    int (*power_)(void*, unsigned*) = nullptr;
    int (*fan_)(void*, unsigned*) = nullptr;
    int (*clock_)(void*, int, unsigned*) = nullptr;
    int (*encoder_)(void*, unsigned*, unsigned*) = nullptr;
    int (*decoder_)(void*, unsigned*, unsigned*) = nullptr;
    int (*limit_)(void*, unsigned*) = nullptr;
};

double counter_value(PDH_HCOUNTER counter) {
    if (!counter) return -1;
    PDH_FMT_COUNTERVALUE value{};
    if (PdhGetFormattedCounterValue(counter, PDH_FMT_DOUBLE, nullptr, &value) != ERROR_SUCCESS) return -1;
    if (value.CStatus != PDH_CSTATUS_VALID_DATA && value.CStatus != PDH_CSTATUS_NEW_DATA) return -1;
    return value.doubleValue;
}

std::wstring lower(std::wstring text) {
    for (wchar_t& c : text) c = static_cast<wchar_t>(std::towlower(c));
    return text;
}

}  // namespace

struct StatsEngine::Impl {
    HANDLE wake = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    Nvml nvml;

    // CPU
    std::vector<CpuTimes> cpu_before, cpu_now;
    HwInfo hwinfo;
    std::vector<std::pair<int, double>> disk_temps;  // index, °C (looked at every 10 s)
    uint64_t disk_temps_at = 0;

    // Performance counters
    PDH_HQUERY query = nullptr;
    PDH_HCOUNTER performance = nullptr, disk_read = nullptr, disk_write = nullptr;
    PDH_HCOUNTER disks_read = nullptr, disks_write = nullptr, disks_idle = nullptr;
    PDH_HQUERY gpu_query = nullptr;
    PDH_HCOUNTER gpu_engines = nullptr, gpu_memory = nullptr;
    PDH_HQUERY power_query = nullptr;
    PDH_HCOUNTER energy_meters = nullptr, power_meters = nullptr, thermal_zones = nullptr;
    std::vector<uint8_t> array_buffer;
    std::unordered_map<uint32_t, double> gpu_by_pid;
    double gpu_total = -1;
    uint64_t gpu_sampled_at = 0;

    // Network
    uint64_t rx_before = 0, tx_before = 0, net_time = 0;
    struct Adapter {
        uint64_t rx = 0, tx = 0;
    };
    std::unordered_map<uint64_t, Adapter> adapters;  // by LUID
    std::unordered_map<uint32_t, std::string> addresses;  // interface index -> IPv4
    uint64_t addresses_at = 0;
    std::vector<StatsSnapshot::NetIO> nets;

    // Processes
    struct Seen {
        int64_t created = 0;
        uint64_t time = 0;
    };
    std::unordered_map<uint32_t, Seen> seen;
    uint64_t procs_time = 0;
    std::vector<uint8_t> process_buffer;
    bool opened = false;

    uint64_t stats_rev = 0, procs_rev = 0;

    // Energy since the PC started or woke. The meter keeps NVML and the power counters open
    // and samples them every 10 seconds while nobody watches: a few system calls, no more.
    power::Energy energy;
    bool energy_started = false;
    uint64_t last_tick = 0, last_unbiased = 0;  // ms; their gap grows while the PC sleeps
    bool meter_open = false;
    std::vector<CpuTimes> meter_before, meter_now;

    ~Impl() {
        close();
        close_meter();
        CloseHandle(wake);
    }

    /// Everything that reading the figures needs. Nothing here exists while nobody is looking.
    void open() {
        if (opened) return;
        opened = true;
        open_meter();
        open_counters();
        process_buffer.assign(512 * 1024, 0);
    }

    /// NVML and the power counters: what the energy meter needs, kept between sessions.
    void open_meter() {
        if (meter_open) return;
        meter_open = true;
        nvml.load();
        if (PdhOpenQueryW(nullptr, 0, &power_query) == ERROR_SUCCESS) {
            if (PdhAddEnglishCounterW(power_query, L"\\Energy Meter(*)\\Power", 0, &energy_meters) != ERROR_SUCCESS)
                energy_meters = nullptr;
            if (PdhAddEnglishCounterW(power_query, L"\\Power Meter(*)\\Power", 0, &power_meters) != ERROR_SUCCESS)
                power_meters = nullptr;
            if (PdhAddEnglishCounterW(power_query, L"\\Thermal Zone Information(*)\\Temperature", 0,
                                      &thermal_zones) != ERROR_SUCCESS)
                thermal_zones = nullptr;
            PdhCollectQueryData(power_query);
        }
    }

    void close_meter() {
        if (!meter_open) return;
        meter_open = false;
        if (power_query) PdhCloseQuery(power_query);
        power_query = nullptr;
        energy_meters = power_meters = thermal_zones = nullptr;
        nvml.unload();
    }

    void close() {
        if (!opened) return;
        opened = false;
        if (query) PdhCloseQuery(query);
        if (gpu_query) PdhCloseQuery(gpu_query);
        query = gpu_query = nullptr;
        performance = disk_read = disk_write = gpu_engines = gpu_memory = nullptr;
        disks_read = disks_write = disks_idle = nullptr;
        hwinfo.close();
        adapters.clear();
        addresses.clear();
        addresses_at = disk_temps_at = 0;
        std::vector<uint8_t>().swap(process_buffer);
        std::vector<uint8_t>().swap(array_buffer);
        gpu_by_pid.clear();
        seen.clear();
        gpu_total = -1;
    }

    void open_counters() {
        if (PdhOpenQueryW(nullptr, 0, &query) == ERROR_SUCCESS) {
            PdhAddEnglishCounterW(query, L"\\Processor Information(_Total)\\% Processor Performance", 0,
                                  &performance);
            PdhAddEnglishCounterW(query, L"\\PhysicalDisk(_Total)\\Disk Read Bytes/sec", 0, &disk_read);
            PdhAddEnglishCounterW(query, L"\\PhysicalDisk(_Total)\\Disk Write Bytes/sec", 0, &disk_write);
            // Each disk on its own: "0 C:", "1 D: E:".
            if (PdhAddEnglishCounterW(query, L"\\PhysicalDisk(*)\\Disk Read Bytes/sec", 0, &disks_read) != ERROR_SUCCESS)
                disks_read = nullptr;
            if (PdhAddEnglishCounterW(query, L"\\PhysicalDisk(*)\\Disk Write Bytes/sec", 0, &disks_write) != ERROR_SUCCESS)
                disks_write = nullptr;
            if (PdhAddEnglishCounterW(query, L"\\PhysicalDisk(*)\\% Idle Time", 0, &disks_idle) != ERROR_SUCCESS)
                disks_idle = nullptr;
        }
        if (PdhOpenQueryW(nullptr, 0, &gpu_query) == ERROR_SUCCESS) {
            PdhAddEnglishCounterW(gpu_query, L"\\GPU Engine(*)\\Utilization Percentage", 0, &gpu_engines);
            if (!nvml.present())
                PdhAddEnglishCounterW(gpu_query, L"\\GPU Adapter Memory(*)\\Dedicated Usage", 0, &gpu_memory);
        }
        // Power and temperature (open_meter): not every PC has these counter sets; a failed
        // add leaves the counter null and the figure is simply not sent.
    }

    /// Every instance of a wildcard counter, as (name, value).
    std::vector<std::pair<std::wstring, double>> instances(PDH_HCOUNTER counter) {
        std::vector<std::pair<std::wstring, double>> out;
        if (!counter) return out;
        DWORD bytes = 0, count = 0;
        if (PdhGetFormattedCounterArrayW(counter, PDH_FMT_DOUBLE, &bytes, &count, nullptr) !=
                static_cast<PDH_STATUS>(PDH_MORE_DATA) ||
            bytes == 0)
            return out;
        std::vector<uint8_t> buffer(bytes);
        auto* items = reinterpret_cast<PDH_FMT_COUNTERVALUE_ITEM_W*>(buffer.data());
        if (PdhGetFormattedCounterArrayW(counter, PDH_FMT_DOUBLE, &bytes, &count, items) != ERROR_SUCCESS) return out;
        for (DWORD i = 0; i < count; i++) {
            const auto& item = items[i];
            if (item.FmtValue.CStatus != PDH_CSTATUS_VALID_DATA && item.FmtValue.CStatus != PDH_CSTATUS_NEW_DATA)
                continue;
            out.emplace_back(item.szName ? lower(item.szName) : std::wstring(), item.FmtValue.doubleValue);
        }
        return out;
    }

    /// Meters report milliwatts. Anything outside 0.1 W ... 2 kW is a meter we don't understand.
    static double watts(double milliwatts) {
        double w = milliwatts / 1000.0;
        return w >= 0.1 && w <= 2000 ? w : -1;
    }

    void sample_power(StatsSnapshot& s) {
        if (power_query && PdhCollectQueryData(power_query) == ERROR_SUCCESS) {
            for (const auto& [name, value] : instances(energy_meters)) {
                // RAPL domains: _pkg is the processor package, _psys the whole platform.
                if (name.find(L"_pkg") != std::wstring::npos) s.cpu_power = std::max(s.cpu_power, watts(value));
                else if (name.find(L"_psys") != std::wstring::npos) s.sys_power = std::max(s.sys_power, watts(value));
            }
            if (s.sys_power < 0) {
                for (const auto& [name, value] : instances(power_meters)) s.sys_power = std::max(s.sys_power, watts(value));
            }
            int zone = 0;
            for (const auto& [name, kelvin] : instances(thermal_zones)) {
                double c = kelvin - 273.15;
                if (!(c > 5 && c < 125)) continue;
                s.sys_temp = std::max(s.sys_temp, c);
                // "\_tz.tz00" and the like: the firmware's names, rarely meaningful.
                std::string label = narrow(name);
                size_t dot = label.find_last_of('.');
                if (dot != std::string::npos) label = label.substr(dot + 1);
                for (char& ch : label) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
                if (label.empty() || label.size() > 16) label = std::to_string(zone);
                s.temps.push_back({"Thermal zone " + label, 'b', c});
                zone++;
            }
        }
        SYSTEM_POWER_STATUS status{};
        if (GetSystemPowerStatus(&status)) {
            s.on_ac = status.ACLineStatus != 0;
            if (!(status.BatteryFlag & 128) && status.BatteryFlag != 255 && status.BatteryLifePercent <= 100) {
                s.battery = status.BatteryLifePercent / 100.0;
                s.charging = (status.BatteryFlag & 8) != 0;
                SYSTEM_BATTERY_STATE battery{};
                if (CallNtPowerInformation(SystemBatteryState, nullptr, 0, &battery, sizeof battery) == 0 &&
                    battery.BatteryPresent) {
                    // Rate is in milliwatts, negative (as a signed number) while discharging.
                    double rate = static_cast<double>(static_cast<LONG>(battery.Rate)) / 1000.0;
                    if (rate > -500 && rate < 500) s.battery_rate = rate;
                }
            }
        }
    }

    bool read_cpu(std::vector<CpuTimes>& out, int cores) {
        out.resize(static_cast<size_t>(cores));
        ULONG got = 0;
        NTSTATUS rc = NtQuerySystemInformation(static_cast<SYSTEM_INFORMATION_CLASS>(kProcessorPerformance),
                                               out.data(), static_cast<ULONG>(out.size() * sizeof(CpuTimes)),
                                               &got);
        if (rc < 0) return false;
        out.resize(got / sizeof(CpuTimes));
        return !out.empty();
    }

    /// The private IPv4 address of each adapter, looked up every 30 seconds.
    void refresh_addresses() {
        if (addresses_at && now_ms() - addresses_at < 30'000) return;
        addresses_at = now_ms();
        addresses.clear();
        MIB_UNICASTIPADDRESS_TABLE* table = nullptr;
        if (GetUnicastIpAddressTable(AF_INET, &table) != NO_ERROR || !table) return;
        for (ULONG i = 0; i < table->NumEntries; i++) {
            const auto& row = table->Table[i];
            const uint8_t* b = reinterpret_cast<const uint8_t*>(&row.Address.Ipv4.sin_addr);
            // Only private and link-local addresses: this is for recognising the network.
            bool local = b[0] == 10 || (b[0] == 172 && (b[1] & 0xF0) == 16) || (b[0] == 192 && b[1] == 168) ||
                         (b[0] == 169 && b[1] == 254) || (b[0] == 100 && (b[1] & 0xC0) == 64);
            if (!local || addresses.count(row.InterfaceIndex)) continue;
            char text[16];
            snprintf(text, sizeof text, "%u.%u.%u.%u", b[0], b[1], b[2], b[3]);
            addresses[row.InterfaceIndex] = text;
        }
        FreeMibTable(table);
    }

    /// Totals for the whole PC, and each adapter's rates since the last look (`seconds` ago;
    /// 0 for the first look).
    void read_network(uint64_t& rx, uint64_t& tx, double seconds = 0) {
        rx = tx = 0;
        MIB_IF_TABLE2* table = nullptr;
        if (GetIfTable2(&table) != NO_ERROR || !table) return;
        refresh_addresses();
        nets.clear();
        std::unordered_map<uint64_t, Adapter> next;
        for (ULONG i = 0; i < table->NumEntries; i++) {
            const MIB_IF_ROW2& row = table->Table[i];
            // Real adapters only: filter drivers and virtual switches would count traffic twice.
            if (!row.InterfaceAndOperStatusFlags.HardwareInterface || row.OperStatus != IfOperStatusUp ||
                row.Type == IF_TYPE_SOFTWARE_LOOPBACK)
                continue;
            rx += row.InOctets;
            tx += row.OutOctets;
            uint64_t luid = row.InterfaceLuid.Value;
            next[luid] = {row.InOctets, row.OutOctets};
            StatsSnapshot::NetIO n;
            n.name = narrow(row.Alias);
            if (n.name.size() > 40) n.name.resize(40);
            n.kind = row.Type == IF_TYPE_IEEE80211 ? 'w' : row.Type == IF_TYPE_ETHERNET_CSMACD ? 'e' : 'o';
            n.speed = row.ReceiveLinkSpeed == ~0ULL ? 0 : row.ReceiveLinkSpeed;
            if (auto a = addresses.find(row.InterfaceIndex); a != addresses.end()) n.ip = a->second;
            if (auto before = adapters.find(luid); before != adapters.end() && seconds > 0.05) {
                n.rx = row.InOctets >= before->second.rx ? double(row.InOctets - before->second.rx) / seconds : 0;
                n.tx = row.OutOctets >= before->second.tx ? double(row.OutOctets - before->second.tx) / seconds : 0;
            }
            nets.push_back(std::move(n));
        }
        adapters.swap(next);
        FreeMibTable(table);
    }

    /// Each physical disk's rates and how busy it is.
    void read_disks(StatsSnapshot& s) {
        auto reads = instances(disks_read), writes = instances(disks_write), idle = instances(disks_idle);
        auto find = [](const std::vector<std::pair<std::wstring, double>>& list, const std::wstring& name) {
            for (const auto& [n, v] : list)
                if (n == name) return v;
            return 0.0;
        };
        // A disk's temperature changes slowly; asking every 10 seconds is plenty.
        if (now_ms() - disk_temps_at > 10'000) {
            disk_temps_at = now_ms();
            disk_temps.clear();
            for (const auto& d : facts->disks) disk_temps.emplace_back(d.index, disk_temperature(d.index));
        }
        for (const auto& [name, value] : reads) {
            if (name == L"_total" || name.empty()) continue;
            StatsSnapshot::DiskIO d;
            d.index = static_cast<int>(std::wcstol(name.c_str(), nullptr, 10));
            size_t space = name.find(L' ');
            if (space != std::wstring::npos) {
                std::string letters = narrow(name.substr(space + 1));
                for (char& c : letters) c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));
                d.letters = letters;
            }
            d.read = std::max(0.0, value);
            d.write = std::max(0.0, find(writes, name));
            d.active = std::clamp(1.0 - find(idle, name) / 100.0, 0.0, 1.0);
            for (const auto& [index, c] : disk_temps)
                if (index == d.index) d.temp = c;
            if (d.temp >= 0) s.temps.push_back({"Disk " + std::to_string(d.index), 'd', d.temp});
            s.disks.push_back(std::move(d));
            if (s.disks.size() >= 12) break;
        }
        std::sort(s.disks.begin(), s.disks.end(), [](const auto& a, const auto& b) { return a.index < b.index; });
    }

    /// Per-process and total GPU use from the "GPU Engine" counters Task Manager also reads.
    void sample_gpu_engines() {
        gpu_sampled_at = now_ms();
        gpu_by_pid.clear();
        gpu_total = -1;
        if (!gpu_query || PdhCollectQueryData(gpu_query) != ERROR_SUCCESS || !gpu_engines) return;
        DWORD bytes = 0, count = 0;
        PDH_STATUS rc = PdhGetFormattedCounterArrayW(gpu_engines, PDH_FMT_DOUBLE, &bytes, &count, nullptr);
        if (rc != static_cast<PDH_STATUS>(PDH_MORE_DATA) || bytes == 0) return;
        array_buffer.resize(bytes);
        auto* items = reinterpret_cast<PDH_FMT_COUNTERVALUE_ITEM_W*>(array_buffer.data());
        if (PdhGetFormattedCounterArrayW(gpu_engines, PDH_FMT_DOUBLE, &bytes, &count, items) != ERROR_SUCCESS)
            return;
        // Instance names look like pid_1234_luid_..._eng_0_engtype_3D. A program's figure is
        // its busiest engine type, the way Task Manager shows it.
        std::unordered_map<std::wstring, double> by_type;
        std::unordered_map<uint32_t, std::unordered_map<std::wstring, double>> by_pid;
        for (DWORD i = 0; i < count; i++) {
            const auto& item = items[i];
            if (item.FmtValue.CStatus != PDH_CSTATUS_VALID_DATA && item.FmtValue.CStatus != PDH_CSTATUS_NEW_DATA)
                continue;
            double value = item.FmtValue.doubleValue;
            if (!(value > 0) || !item.szName) continue;
            const wchar_t* pid_at = std::wcsstr(item.szName, L"pid_");
            const wchar_t* type_at = std::wcsstr(item.szName, L"engtype_");
            if (!pid_at || !type_at) continue;
            uint32_t pid = static_cast<uint32_t>(std::wcstoul(pid_at + 4, nullptr, 10));
            std::wstring type(type_at + 8);
            by_type[type] += value;
            by_pid[pid][type] += value;
        }
        double total = 0;
        for (auto& [type, value] : by_type) total = std::max(total, value);
        gpu_total = std::min(1.0, total / 100.0);
        for (auto& [pid, types] : by_pid) {
            double best = 0;
            for (auto& [type, value] : types) best = std::max(best, value);
            gpu_by_pid[pid] = std::min(1.0, best / 100.0);
        }
    }

    uint64_t pdh_vram_used() {
        if (!gpu_memory) return 0;
        DWORD bytes = 0, count = 0;
        if (PdhGetFormattedCounterArrayW(gpu_memory, PDH_FMT_LARGE, &bytes, &count, nullptr) !=
                static_cast<PDH_STATUS>(PDH_MORE_DATA) ||
            bytes == 0)
            return 0;
        std::vector<uint8_t> buffer(bytes);
        auto* items = reinterpret_cast<PDH_FMT_COUNTERVALUE_ITEM_W*>(buffer.data());
        if (PdhGetFormattedCounterArrayW(gpu_memory, PDH_FMT_LARGE, &bytes, &count, items) != ERROR_SUCCESS)
            return 0;
        long long most = 0;
        for (DWORD i = 0; i < count; i++) most = std::max<long long>(most, items[i].FmtValue.largeValue);
        return static_cast<uint64_t>(most);
    }

    /// Takes first readings so the next sample has something to subtract from.
    const HardwareFacts* facts = nullptr;

    void baseline(const SystemInfo& info) {
        read_cpu(cpu_before, info.cores);
        if (query) PdhCollectQueryData(query);
        if (gpu_query) PdhCollectQueryData(gpu_query);
        if (power_query) PdhCollectQueryData(power_query);
        read_network(rx_before, tx_before);
        net_time = now_ms();
        seen.clear();
        procs_time = 0;
    }

    /// When the PC last started or woke, as (Unix seconds, "boot" or "wake").
    static std::pair<int64_t, const char*> start_point() {
        const int64_t now = unix_time();
        const uint64_t up = GetTickCount64() / 1000;
        ULONGLONG woke = 0;  // interrupt time of the last wake, in 100 ns units (0: never slept)
        if (CallNtPowerInformation(LastWakeTime, nullptr, 0, &woke, sizeof woke) == 0 && woke > 0) {
            // The tick count runs on the same clock as interrupt time, sleep included.
            ULONGLONG nowi = GetTickCount64() * 10'000ULL;
            if (nowi > woke) {
                uint64_t ago = (nowi - woke) / 10'000'000ULL;
                if (ago < up) return {now - static_cast<int64_t>(ago), "wake"};
            }
        }
        return {now - static_cast<int64_t>(up), "boot"};
    }

    /// Starts the count at the last boot or wake when that was a few minutes ago (Halcyon Link
    /// starting with Windows), the minutes before the first sample estimated from it;
    /// otherwise it counts from now.
    void begin_energy(double first_watts, bool estimate) {
        auto [at, from] = start_point();
        const int64_t now = unix_time();
        if (now - at <= 15 * 60) {
            energy.reset(at, from);
            energy.add(first_watts, estimate, 0);
            energy.add(first_watts, true, static_cast<uint64_t>(now - at) * 1000, UINT64_MAX);
            energy_clock_offset = now_ms() - static_cast<uint64_t>(now - at) * 1000;
        } else {
            energy.reset(now, "start");
            energy_clock_offset = 0;
            energy.add(first_watts, estimate, now_ms());
        }
        energy_started = true;
    }
    uint64_t energy_clock_offset = 0;

    /// The PC slept since the last sample when its sleep-aware clock moved on more than its
    /// awake-only one.
    bool slept() {
        uint64_t tick = GetTickCount64();
        ULONGLONG unbiased = 0;
        QueryUnbiasedInterruptTime(&unbiased);
        uint64_t awake = unbiased / 10'000;
        bool out = last_tick && tick - last_tick > (awake - last_unbiased) + 5'000;
        last_tick = tick;
        last_unbiased = awake;
        return out;
    }

    void count_energy(StatsSnapshot& s) {
        if (s.power.parts.empty()) return;
        if (slept() || !energy_started) {
            begin_energy(s.power.total, s.power.estimate);
        } else {
            uint64_t t = now_ms();
            energy.add(s.power.total, s.power.estimate, t > energy_clock_offset ? t - energy_clock_offset : t);
        }
        s.energy.wh = energy.wh();
        s.energy.peak = energy.peak();
        s.energy.since = energy.since();
        s.energy.from = energy.from();
        s.energy.estimate = energy.estimate();
    }

    /// Every part's power, from what was measured this sample and estimates for the rest.
    void compute_power(StatsSnapshot& s, const std::vector<Sensor>& hw_powers, bool hw_fans) {
        power::Inputs in;
        in.laptop = s.battery >= 0;
        in.cpu_w = s.cpu_power;
        in.cpu_load = s.cpu;
        in.gpu_w = s.gpu_power;
        double psu = -1, mem = -1, gpu = -1;
        for (const Sensor& x : hw_powers) {
            if (x.kind == 's') psu = std::max(psu, x.value);
            else if (x.kind == 'm') mem = std::max(mem, x.value);
            else if (x.kind == 'g') gpu = std::max(gpu, x.value);
        }
        if (in.gpu_w < 0 && gpu >= 0) in.gpu_w = gpu;
        in.mem_w = mem;
        if (facts) {
            in.dimms = facts->ram_slots_used;
            in.ram_type = facts->ram_type;
            for (const auto& d : facts->disks) {
                power::Inputs::Disk disk{d.bus, d.ssd, 0};
                for (const auto& io : s.disks)
                    if (io.index == d.index) disk.active = io.active;
                in.disks.push_back(std::move(disk));
            }
        }
        in.ram_gb = static_cast<double>(s.ram_total) / (1u << 30);
        in.fans_known = hw_fans;
        for (const Sensor& f : s.fans)
            if (f.kind != 'g') in.fan_rpm.push_back(f.value);
        if (psu > 0) {
            in.measured_total = psu;
            in.measured_source = "psu";
        } else if (in.laptop && !s.on_ac && s.battery_rate < -0.5) {
            in.measured_total = -s.battery_rate;
            in.measured_source = "battery";
        } else if (s.sys_power > 0) {
            in.measured_total = s.sys_power;
            in.measured_source = "psys";
        }
        s.power = power::estimate(in);
    }

    /// While nobody watches: just enough for the energy count, every 10 seconds.
    void meter_sample(const SystemInfo& info) {
        open_meter();
        StatsSnapshot s;
        if (read_cpu(meter_now, info.cores) && meter_now.size() == meter_before.size()) {
            double busy = 0, all = 0;
            for (size_t i = 0; i < meter_now.size(); i++) {
                double a = double(meter_now[i].kernel.QuadPart - meter_before[i].kernel.QuadPart) +
                           double(meter_now[i].user.QuadPart - meter_before[i].user.QuadPart);
                busy += a - double(meter_now[i].idle.QuadPart - meter_before[i].idle.QuadPart);
                all += a;
            }
            s.cpu = all > 0 ? std::clamp(busy / all, 0.0, 1.0) : 0.0;
        }
        meter_before.swap(meter_now);
        nvml.read(s);
        sample_power(s);
        MEMORYSTATUSEX memory{};
        memory.dwLength = sizeof memory;
        if (GlobalMemoryStatusEx(&memory)) s.ram_total = memory.ullTotalPhys;
        compute_power(s, {}, false);
        count_energy(s);
    }

    std::shared_ptr<StatsSnapshot> sample_stats(const SystemInfo& info) {
        auto s = std::make_shared<StatsSnapshot>();
        s->revision = ++stats_rev;

        if (read_cpu(cpu_now, info.cores) && cpu_now.size() == cpu_before.size()) {
            double busy_sum = 0, all_sum = 0;
            for (size_t i = 0; i < cpu_now.size(); i++) {
                double idle = double(cpu_now[i].idle.QuadPart - cpu_before[i].idle.QuadPart);
                // Kernel time includes idle time.
                double all = double(cpu_now[i].kernel.QuadPart - cpu_before[i].kernel.QuadPart) +
                             double(cpu_now[i].user.QuadPart - cpu_before[i].user.QuadPart);
                double busy = all > 0 ? std::clamp(1.0 - idle / all, 0.0, 1.0) : 0.0;
                s->cores.push_back(static_cast<float>(busy));
                busy_sum += all - idle;
                all_sum += all;
            }
            s->cpu = all_sum > 0 ? std::clamp(busy_sum / all_sum, 0.0, 1.0) : 0.0;
        }
        cpu_before.swap(cpu_now);

        if (query && PdhCollectQueryData(query) == ERROR_SUCCESS) {
            double percent = counter_value(performance);
            if (percent > 0 && info.base_mhz > 0) s->cpu_mhz = info.base_mhz * percent / 100.0;
            s->disk_read = counter_value(disk_read);
            s->disk_write = counter_value(disk_write);
            read_disks(*s);
        }

        PERFORMANCE_INFORMATION perf{};
        perf.cb = sizeof perf;
        if (GetPerformanceInfo(&perf, sizeof perf)) {
            uint64_t page = perf.PageSize;
            s->processes = perf.ProcessCount;
            s->threads = perf.ThreadCount;
            s->handles = perf.HandleCount;
            s->commit = perf.CommitTotal * page;
            s->commit_limit = perf.CommitLimit * page;
            s->cached = perf.SystemCache * page;
            s->paged_pool = perf.KernelPaged * page;
            s->nonpaged_pool = perf.KernelNonpaged * page;
        }

        MEMORYSTATUSEX memory{};
        memory.dwLength = sizeof memory;
        if (GlobalMemoryStatusEx(&memory)) {
            s->ram_total = memory.ullTotalPhys;
            s->ram_used = memory.ullTotalPhys - memory.ullAvailPhys;
        }

        s->vram_total = info.vram;
        if (nvml.present()) {
            nvml.read(*s);
        } else if (!info.gpu.empty()) {
            if (now_ms() - gpu_sampled_at > 900) sample_gpu_engines();
            s->gpu = gpu_total;
            s->vram_used = pdh_vram_used();
        }

        uint64_t rx = 0, tx = 0, t = now_ms();
        double seconds = static_cast<double>(t - net_time) / 1000.0;
        read_network(rx, tx, seconds);
        s->nets = nets;
        if (seconds > 0.05) {
            s->net_rx = rx >= rx_before ? double(rx - rx_before) / seconds : 0;
            s->net_tx = tx >= tx_before ? double(tx - tx_before) / seconds : 0;
        }
        rx_before = rx;
        tx_before = tx;
        net_time = t;

        s->uptime = GetTickCount64() / 1000;
        sample_power(*s);
        if (s->gpu_temp >= 0) s->temps.push_back({"GPU", 'g', s->gpu_temp});
        double hw_cpu = -1, hw_power = -1;
        std::vector<Sensor> hw_powers;
        bool hw = hwinfo.read(s->temps, s->fans, hw_cpu, hw_power, &hw_powers);
        if (hw) {
            if (hw_cpu >= 0) s->cpu_temp = hw_cpu;
            if (s->cpu_power < 0 && hw_power >= 0) s->cpu_power = hw_power;
        }
        compute_power(*s, hw_powers, hw && !s->fans.empty());
        count_energy(*s);


        DWORD drives = GetLogicalDrives();
        for (int i = 0; i < 26; i++) {
            if (!(drives & (1u << i))) continue;
            wchar_t root[] = {static_cast<wchar_t>(L'A' + i), L':', L'\\', 0};
            if (GetDriveTypeW(root) != DRIVE_FIXED) continue;
            ULARGE_INTEGER free_bytes{}, total{};
            if (!GetDiskFreeSpaceExW(root, nullptr, &total, &free_bytes) || total.QuadPart == 0) continue;
            s->drives.push_back({std::string(1, static_cast<char>('A' + i)) + ":",
                                 total.QuadPart - free_bytes.QuadPart, total.QuadPart});
        }
        return s;
    }

    std::shared_ptr<ProcsSnapshot> sample_procs(const SystemInfo& info) {
        ULONG needed = 0;
        NTSTATUS rc;
        for (int attempt = 0; attempt < 4; attempt++) {
            rc = NtQuerySystemInformation(static_cast<SYSTEM_INFORMATION_CLASS>(kProcessInformation),
                                          process_buffer.data(), static_cast<ULONG>(process_buffer.size()),
                                          &needed);
            if (rc != kLengthMismatch) break;
            process_buffer.resize(std::max<size_t>(needed + 64 * 1024, process_buffer.size() * 2));
        }
        if (rc < 0) return nullptr;
        sample_gpu_engines();

        uint64_t t = now_ms();
        double wall = procs_time ? static_cast<double>(t - procs_time) / 1000.0 : 0;
        procs_time = t;
        double capacity = wall * info.cores * 1e7;  // process times are in 100 ns units

        struct Group {
            ProcRow row;
            uint64_t largest = 0;
        };
        std::unordered_map<std::wstring, Group> groups;
        std::unordered_map<uint32_t, Seen> next;
        const uint8_t* at = process_buffer.data();
        const uint8_t* end = at + process_buffer.size();
        for (;;) {
            if (at + sizeof(ProcessInfo) > end) break;
            const auto* p = reinterpret_cast<const ProcessInfo*>(at);
            uint32_t pid = static_cast<uint32_t>(reinterpret_cast<uintptr_t>(p->pid));
            if (pid != 0 && p->image_name.Buffer && p->image_name.Length > 0) {
                uint64_t time = static_cast<uint64_t>(p->user_time.QuadPart + p->kernel_time.QuadPart);
                next[pid] = {p->create_time.QuadPart, time};
                double cpu = 0;
                auto before = seen.find(pid);
                if (capacity > 0 && before != seen.end() && before->second.created == p->create_time.QuadPart &&
                    time >= before->second.time)
                    cpu = double(time - before->second.time) / capacity;

                std::wstring name(p->image_name.Buffer, p->image_name.Length / sizeof(wchar_t));
                Group& g = groups[lower(name)];
                uint64_t mem = static_cast<uint64_t>(std::max<LONGLONG>(0, p->private_working_set.QuadPart));
                if (g.row.name.empty() || mem > g.largest) {
                    if (g.row.name.empty()) g.row.count = 0;
                    g.row.name = narrow(name);
                    g.row.pid = pid;
                    g.largest = mem;
                }
                g.row.count++;
                g.row.cpu += cpu;
                g.row.mem += mem;
                if (auto gpu = gpu_by_pid.find(pid); gpu != gpu_by_pid.end())
                    g.row.gpu = std::min(1.0, std::max(0.0, g.row.gpu) + gpu->second);
            }
            if (p->next_entry == 0) break;
            at += p->next_entry;
        }
        seen.swap(next);

        auto out = std::make_shared<ProcsSnapshot>();
        out->revision = ++procs_rev;
        std::vector<ProcRow> rows;
        rows.reserve(groups.size());
        for (auto& [key, g] : groups) {
            g.row.cpu = std::clamp(g.row.cpu, 0.0, 1.0);
            // When the GPU counters work at all, a program that isn't listed is using none.
            if (g.row.gpu < 0 && gpu_total >= 0) g.row.gpu = 0;
            rows.push_back(std::move(g.row));
        }
        // The busiest 40, then the 20 largest of the rest, so both ways of sorting are useful.
        std::sort(rows.begin(), rows.end(), [](const ProcRow& a, const ProcRow& b) {
            return a.cpu != b.cpu ? a.cpu > b.cpu : a.mem > b.mem;
        });
        size_t head = std::min<size_t>(rows.size(), 40);
        std::sort(rows.begin() + static_cast<ptrdiff_t>(head), rows.end(),
                  [](const ProcRow& a, const ProcRow& b) { return a.mem > b.mem; });
        if (rows.size() > 60) rows.resize(60);
        out->rows = std::move(rows);
        return out;
    }
};

StatsEngine::StatsEngine() : impl_(std::make_unique<Impl>()) {
    SYSTEM_INFO system{};
    GetSystemInfo(&system);
    info_.cores = static_cast<int>(system.dwNumberOfProcessors);
    info_.host = narrow(computer_name());

    const wchar_t* cpu_key = L"HARDWARE\\DESCRIPTION\\System\\CentralProcessor\\0";
    info_.cpu = registry_text(HKEY_LOCAL_MACHINE, cpu_key, L"ProcessorNameString");
    info_.base_mhz = registry_number(HKEY_LOCAL_MACHINE, cpu_key, L"~MHz");
    info_.hw = read_hardware_facts();
    impl_->facts = &info_.hw;

    const wchar_t* os_key = L"SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion";
    std::string product = registry_text(HKEY_LOCAL_MACHINE, os_key, L"ProductName");
    std::string build = registry_text(HKEY_LOCAL_MACHINE, os_key, L"CurrentBuildNumber");
    std::string display = registry_text(HKEY_LOCAL_MACHINE, os_key, L"DisplayVersion");
    // Windows 11 still calls itself "Windows 10" in this key.
    if (std::atoi(build.c_str()) >= 22000) {
        if (size_t at = product.find("Windows 10"); at != std::string::npos) product.replace(at, 10, "Windows 11");
    }
    info_.os = product.empty() ? "Windows" : product;
    if (!display.empty()) info_.os += " " + display;

    MEMORYSTATUSEX memory{};
    memory.dwLength = sizeof memory;
    if (GlobalMemoryStatusEx(&memory)) info_.ram = memory.ullTotalPhys;

    // The graphics card with the most memory of its own is the one worth reporting.
    Com<IDXGIFactory1> factory;
    if (SUCCEEDED(CreateDXGIFactory1(__uuidof(IDXGIFactory1), factory.put_void()))) {
        Com<IDXGIAdapter1> adapter;
        for (UINT i = 0; factory->EnumAdapters1(i, adapter.put()) == S_OK; i++) {
            DXGI_ADAPTER_DESC1 d{};
            if (FAILED(adapter->GetDesc1(&d)) || (d.Flags & DXGI_ADAPTER_FLAG_SOFTWARE)) continue;
            if (info_.gpu.empty() || d.DedicatedVideoMemory > info_.vram) {
                info_.gpu = narrow(d.Description);
                info_.vram = d.DedicatedVideoMemory;
            }
        }
    }
}

StatsEngine::~StatsEngine() { stop(); }

void StatsEngine::start(std::function<void()> on_change) {
    if (thread_.joinable()) return;
    on_change_ = std::move(on_change);
    stopping_ = false;
    thread_ = std::thread([this] { run(); });
}

void StatsEngine::stop() {
    if (!thread_.joinable()) return;
    stopping_ = true;
    SetEvent(impl_->wake);
    thread_.join();
}

void StatsEngine::set_demand(bool stats, bool procs) {
    bool changed = want_stats_.exchange(stats) != stats;
    changed |= want_procs_.exchange(procs) != procs;
    if (changed) SetEvent(impl_->wake);
}

void StatsEngine::set_interval(int seconds) { interval_ = std::clamp(seconds, 1, 10); }

std::shared_ptr<const StatsSnapshot> StatsEngine::stats() const {
    std::lock_guard lock(mutex_);
    return stats_;
}

std::shared_ptr<const ProcsSnapshot> StatsEngine::procs() const {
    std::lock_guard lock(mutex_);
    return procs_;
}

void StatsEngine::run() {
    SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_BELOW_NORMAL);
    bool active = false;
    uint64_t next = 0, round = 0;
    while (!stopping_) {
        bool stats = want_stats_, procs = want_procs_;
        if (!stats || !procs) {
            // Old readings must not be mistaken for current ones when watching resumes.
            std::lock_guard lock(mutex_);
            if (!stats) stats_.reset();
            if (!procs) procs_.reset();
            if (!procs) impl_->procs_time = 0;
        }
        if (!stats && !procs) {
            active = false;
            impl_->close();
            // Nobody watches: only the energy count goes on, every 10 seconds.
            impl_->meter_sample(info_);
            WaitForSingleObject(impl_->wake, 10'000);
            continue;
        }
        uint64_t t = now_ms();
        if (!active) {
            impl_->open();
            impl_->baseline(info_);
            active = true;
            next = t + 500;
        }
        // A first look at the programs that is never shown: processor use is the difference
        // between two looks, and one alone would say that every program is idle.
        if (procs && impl_->procs_time == 0) impl_->sample_procs(info_);
        if (t < next) {
            WaitForSingleObject(impl_->wake, static_cast<DWORD>(next - t));
            continue;
        }
        next = t + static_cast<uint64_t>(std::clamp(interval_.load(), 1, 10)) * 1000;
        round++;
        std::shared_ptr<StatsSnapshot> s;
        std::shared_ptr<ProcsSnapshot> p;
        if (stats) s = impl_->sample_stats(info_);
        if (procs && round % 2 == 1) p = impl_->sample_procs(info_);
        {
            std::lock_guard lock(mutex_);
            if (s) stats_ = s;
            if (p) procs_ = p;
        }
        if ((s || p) && on_change_) on_change_();
    }
}

}  // namespace hl
