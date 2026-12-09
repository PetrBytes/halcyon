#include <windows.h>

#include <winioctl.h>

#include <algorithm>
#include <cstring>

#include "sensors.h"
#include "util.h"

namespace hl {

namespace {

std::string trim(std::string s) {
    while (!s.empty() && (s.back() == ' ' || s.back() == '\0')) s.pop_back();
    size_t start = s.find_first_not_of(' ');
    return start == std::string::npos ? std::string() : s.substr(start);
}

/// A fixed-size text field from shared memory, which may not end in a zero.
std::string field(const uint8_t* at, size_t size) {
    size_t n = 0;
    while (n < size && at[n]) n++;
    std::string s(reinterpret_cast<const char*>(at), n);
    // HWiNFO writes the system code page; keep plain ASCII and drop the rest.
    std::string out;
    for (char c : s) out += (static_cast<unsigned char>(c) < 0x80 && c >= 0x20) ? c : ' ';
    return trim(out);
}

bool contains(const std::string& text, const char* word) {
    std::string a = text, b = word;
    for (char& c : a) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    for (char& c : b) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return a.find(b) != std::string::npos;
}

const char* memory_type(uint8_t t) {
    switch (t) {
    case 0x12: return "DDR";
    case 0x13: return "DDR2";
    case 0x18: return "DDR3";
    case 0x1A: return "DDR4";
    case 0x1B: return "LPDDR";
    case 0x1C: return "LPDDR2";
    case 0x1D: return "LPDDR3";
    case 0x1E: return "LPDDR4";
    case 0x22: return "DDR5";
    case 0x23: return "LPDDR5";
    default: return "";
    }
}

const char* form_factor(uint8_t f) {
    switch (f) {
    case 0x09: return "DIMM";
    case 0x0D: return "SODIMM";
    case 0x0B: return "Row of chips";
    default: return "";
    }
}

void read_smbios(HardwareFacts& f) {
    UINT size = GetSystemFirmwareTable(0x52534D42 /* 'RSMB' */, 0, nullptr, 0);
    if (size < 8 || size > 4 * 1024 * 1024) return;
    std::vector<uint8_t> data(size);
    if (GetSystemFirmwareTable(0x52534D42 /* 'RSMB' */, 0, data.data(), size) != size) return;
    uint32_t length = 0;
    std::memcpy(&length, data.data() + 4, 4);
    const uint8_t* at = data.data() + 8;
    const uint8_t* end = at + std::min<size_t>(length, size - 8);
    while (at + 4 <= end) {
        uint8_t type = at[0], len = at[1];
        if (len < 4 || at + len > end) break;
        if (type == 17) {
            f.ram_slots++;
            uint16_t mb = len > 0x0D ? static_cast<uint16_t>(at[0x0C] | at[0x0D] << 8) : 0;
            if (mb != 0 && mb != 0xFFFF) {
                f.ram_slots_used++;
                if (len > 0x12 && f.ram_type.empty()) f.ram_type = memory_type(at[0x12]);
                if (len > 0x0E && f.ram_form.empty()) f.ram_form = form_factor(at[0x0E]);
                int speed = len > 0x16 ? at[0x15] | at[0x16] << 8 : 0;
                int configured = len > 0x21 ? at[0x20] | at[0x21] << 8 : 0;
                int s = configured > 0 && configured < 0xFFFF ? configured : speed;
                if (s > 0 && s < 0xFFFF) f.ram_speed = std::max(f.ram_speed, s);
            }
        }
        if (type == 127) break;
        // Strings follow the formatted part, ending with two zeros.
        const uint8_t* s = at + len;
        while (s + 1 < end && !(s[0] == 0 && s[1] == 0)) s++;
        at = s + 2;
    }
}

void read_processor(HardwareFacts& f) {
    DWORD bytes = 0;
    GetLogicalProcessorInformationEx(RelationAll, nullptr, &bytes);
    if (bytes == 0 || bytes > 4 * 1024 * 1024) return;
    std::vector<uint8_t> data(bytes);
    auto* first = reinterpret_cast<SYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX*>(data.data());
    if (!GetLogicalProcessorInformationEx(RelationAll, first, &bytes)) return;
    for (DWORD off = 0; off + sizeof(DWORD) * 2 <= bytes;) {
        auto* item = reinterpret_cast<SYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX*>(data.data() + off);
        if (item->Size == 0) break;
        switch (item->Relationship) {
        case RelationProcessorCore: f.physical_cores++; break;
        case RelationProcessorPackage: f.sockets++; break;
        case RelationCache:
            if (item->Cache.Level == 1) f.l1 += item->Cache.CacheSize;
            else if (item->Cache.Level == 2) f.l2 += item->Cache.CacheSize;
            else if (item->Cache.Level == 3) f.l3 += item->Cache.CacheSize;
            break;
        default: break;
        }
        off += item->Size;
    }
    f.virtualization = IsProcessorFeaturePresent(21 /* PF_VIRT_FIRMWARE_ENABLED */) != FALSE;
}

HANDLE open_disk(int index) {
    wchar_t path[40];
    swprintf(path, 40, L"\\\\.\\PhysicalDrive%d", index);
    // No access rights: enough to ask the device what it is, without administrator rights.
    return CreateFileW(path, 0, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING, 0, nullptr);
}

const char* bus_name(STORAGE_BUS_TYPE bus) {
    switch (bus) {
    case BusTypeNvme: return "NVMe";
    case BusTypeSata: return "SATA";
    case BusTypeAta: return "ATA";
    case BusTypeUsb: return "USB";
    case BusTypeScsi: return "SCSI";
    case BusTypeSas: return "SAS";
    case BusTypeRAID: return "RAID";
    case BusTypeSd: return "SD";
    case BusTypeMmc: return "eMMC";
    case BusTypeSpaces: return "Storage Spaces";
    case BusTypeFileBackedVirtual: return "Virtual";
    default: return "";
    }
}

void read_disks(HardwareFacts& f) {
    for (int i = 0; i < 16; i++) {
        HANDLE h = open_disk(i);
        if (h == INVALID_HANDLE_VALUE) continue;
        HardwareFacts::Disk d;
        d.index = i;
        STORAGE_PROPERTY_QUERY q{};
        q.PropertyId = StorageDeviceProperty;
        q.QueryType = PropertyStandardQuery;
        uint8_t buffer[1024] = {};
        DWORD got = 0;
        if (DeviceIoControl(h, IOCTL_STORAGE_QUERY_PROPERTY, &q, sizeof q, buffer, sizeof buffer, &got, nullptr) &&
            got >= sizeof(STORAGE_DEVICE_DESCRIPTOR)) {
            auto* desc = reinterpret_cast<STORAGE_DEVICE_DESCRIPTOR*>(buffer);
            auto text = [&](DWORD offset) {
                return offset && offset < got ? field(buffer + offset, got - offset) : std::string();
            };
            std::string vendor = text(desc->VendorIdOffset), product = text(desc->ProductIdOffset);
            d.model = vendor.empty() || contains(product, vendor.c_str()) ? product : vendor + " " + product;
            d.bus = bus_name(desc->BusType);
        }
        q.PropertyId = StorageDeviceSeekPenaltyProperty;
        DEVICE_SEEK_PENALTY_DESCRIPTOR seek{};
        if (DeviceIoControl(h, IOCTL_STORAGE_QUERY_PROPERTY, &q, sizeof q, &seek, sizeof seek, &got, nullptr) &&
            got >= sizeof seek)
            d.ssd = !seek.IncursSeekPenalty;
        if (d.bus == "NVMe") d.ssd = true;
        DISK_GEOMETRY_EX geometry{};
        if (DeviceIoControl(h, IOCTL_DISK_GET_DRIVE_GEOMETRY_EX, nullptr, 0, &geometry, sizeof geometry, &got, nullptr))
            d.size = static_cast<uint64_t>(geometry.DiskSize.QuadPart);
        CloseHandle(h);
        if (d.model.size() > 64) d.model.resize(64);
        f.disks.push_back(std::move(d));
    }
}

}  // namespace

HardwareFacts read_hardware_facts() {
    HardwareFacts f;
    read_processor(f);
    read_smbios(f);
    read_disks(f);
    return f;
}

double disk_temperature(int index) {
    HANDLE h = open_disk(index);
    if (h == INVALID_HANDLE_VALUE) return -1;
    STORAGE_PROPERTY_QUERY q{};
    q.PropertyId = StorageDeviceTemperatureProperty;
    q.QueryType = PropertyStandardQuery;
    uint8_t buffer[512] = {};
    DWORD got = 0;
    double c = -1;
    if (DeviceIoControl(h, IOCTL_STORAGE_QUERY_PROPERTY, &q, sizeof q, buffer, sizeof buffer, &got, nullptr) &&
        got >= sizeof(STORAGE_TEMPERATURE_DATA_DESCRIPTOR)) {
        auto* d = reinterpret_cast<STORAGE_TEMPERATURE_DATA_DESCRIPTOR*>(buffer);
        if (d->InfoCount > 0) {
            int t = d->TemperatureInfo[0].Temperature;
            if (t > 0 && t < 120) c = t;
        }
    }
    CloseHandle(h);
    return c;
}

// ---------------------------------------------------------------- HWiNFO

HwInfo::~HwInfo() { close(); }

void HwInfo::close() {
    if (view_) UnmapViewOfFile(view_);
    if (mapping_) CloseHandle(mapping_);
    view_ = nullptr;
    mapping_ = nullptr;
}

bool HwInfo::read(std::vector<Sensor>& temps, std::vector<Sensor>& fans, double& cpu_temp, double& cpu_power,
                  std::vector<Sensor>* powers) {
    if (!view_) {
        // Looking for it costs a system call; when it isn't there, look again in 10 seconds.
        if (now_ms() < retry_at_) return false;
        retry_at_ = now_ms() + 10'000;
        mapping_ = OpenFileMappingW(FILE_MAP_READ, FALSE, L"Global\\HWiNFO_SENS_SM2");
        if (!mapping_) return false;
        view_ = static_cast<const uint8_t*>(MapViewOfFile(mapping_, FILE_MAP_READ, 0, 0, 0));
        if (!view_) {
            close();
            return false;
        }
    }
    MEMORY_BASIC_INFORMATION mbi{};
    if (!VirtualQuery(view_, &mbi, sizeof mbi)) {
        close();
        return false;
    }
    size_t mapped = mbi.RegionSize;
    auto u32 = [&](size_t off) {
        uint32_t v = 0;
        if (off + 4 <= mapped) std::memcpy(&v, view_ + off, 4);
        return v;
    };
    if (mapped < 44 || (std::memcmp(view_, "SiWH", 4) != 0 && std::memcmp(view_, "HWiS", 4) != 0)) {
        close();  // "DEAD": HWiNFO stopped sharing
        return false;
    }
    uint32_t sensor_off = u32(20), sensor_size = u32(24), sensor_count = u32(28);
    uint32_t reading_off = u32(32), reading_size = u32(36), reading_count = u32(40);
    if (sensor_size < 136 + 128 || reading_size < 316 || sensor_count > 1024 || reading_count > 16384) return false;

    auto sensor_name = [&](uint32_t index) -> std::string {
        size_t at = sensor_off + static_cast<size_t>(index) * sensor_size;
        if (index >= sensor_count || at + sensor_size > mapped) return {};
        std::string user = field(view_ + at + 136, 128);
        return user.empty() ? field(view_ + at + 8, 128) : user;
    };

    std::vector<Sensor> found_temps, found_fans;
    double package = -1, die = -1, core_max = -1, power = -1;
    for (uint32_t i = 0; i < reading_count; i++) {
        size_t at = reading_off + static_cast<size_t>(i) * reading_size;
        if (at + 316 > mapped) break;
        uint32_t type = u32(at), sensor = u32(at + 4);
        if (type != 1 && type != 3 && type != 5) continue;  // temperature, fan, power
        std::string label = field(view_ + at + 140, 128);
        if (label.empty()) label = field(view_ + at + 12, 128);
        double value = 0;
        std::memcpy(&value, view_ + at + 284, 8);
        if (label.empty() || !(value == value)) continue;
        std::string group = sensor_name(sensor);
        if (type == 5) {
            if (contains(label, "CPU Package Power") || contains(label, "CPU PPT")) power = std::max(power, value);
            if (powers && value >= 0 && value < 3000 && powers->size() < 64) {
                // The rest go to the power breakdown: a power supply's input, memory, graphics.
                char kind = 'o';
                if (contains(group, "PSU") || contains(label, "Power In") || contains(label, "Input Power") ||
                    contains(label, "Total Power"))
                    kind = 's';
                else if (contains(group, "GPU") || contains(label, "GPU"))
                    kind = 'g';
                else if (contains(label, "DRAM") || contains(label, "Memory") || contains(label, "DIMM"))
                    kind = 'm';
                else if (contains(group, "CPU") || contains(label, "CPU") || contains(label, "Core"))
                    kind = 'c';
                powers->push_back({label, kind, value});
            }
            continue;
        }
        if (type == 3) {
            if (value < 0 || value > 20000) continue;
            found_fans.push_back({label, contains(group, "GPU") || contains(label, "GPU") ? 'g' : 'o', value});
            continue;
        }
        if (value < -40 || value > 150 || contains(label, "distance") || contains(label, "tjmax")) continue;
        char kind = 'b';
        if (contains(group, "CPU") || contains(label, "CPU") || contains(label, "Core") || contains(label, "Tctl") ||
            contains(label, "CCD"))
            kind = 'c';
        if (contains(group, "GPU") || contains(label, "GPU")) kind = 'g';
        if (contains(group, "S.M.A.R.T") || contains(group, "Drive") || contains(group, "NVMe") ||
            contains(label, "Drive"))
            kind = 'd';
        if (kind == 'c') {
            if (contains(label, "CPU Package") || contains(label, "Tctl/Tdie")) package = std::max(package, value);
            else if (contains(label, "CPU Die")) die = std::max(die, value);
            else if (contains(label, "Core Max")) core_max = std::max(core_max, value);
        }
        found_temps.push_back({kind == 'd' && !group.empty() ? group + " " + label : label, kind, value});
    }
    // Per-core readings are many; the summaries come first so a capped list keeps them.
    std::stable_sort(found_temps.begin(), found_temps.end(), [](const Sensor& a, const Sensor& b) {
        auto rank = [](const Sensor& s) {
            bool core = s.kind == 'c' && (s.name.rfind("Core ", 0) == 0 || s.name.rfind("P-core", 0) == 0 ||
                                          s.name.rfind("E-core", 0) == 0);
            return core ? 1 : 0;
        };
        return rank(a) < rank(b);
    });
    if (found_temps.size() > 32) found_temps.resize(32);
    if (found_fans.size() > 16) found_fans.resize(16);
    for (auto& s : found_temps)
        if (s.name.size() > 48) s.name.resize(48);
    for (auto& s : found_fans)
        if (s.name.size() > 48) s.name.resize(48);
    temps.insert(temps.end(), found_temps.begin(), found_temps.end());
    fans.insert(fans.end(), found_fans.begin(), found_fans.end());
    double best = package >= 0 ? package : die >= 0 ? die : core_max;
    if (best >= 0) cpu_temp = best;
    if (power >= 0) cpu_power = power;
    return true;
}

}  // namespace hl
