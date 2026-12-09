// Hardware details and sensors beyond what Windows' own counters give:
//  - facts read once: processor caches, cores and sockets, memory speed, type and slots
//    (SMBIOS), and each disk's model and kind;
//  - live: every temperature and fan HWiNFO publishes, when it runs with "Shared Memory
//    Support" on, and each disk's own temperature where its driver reports it.
// Nothing here needs a driver or administrator rights.
#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace hl {

struct HardwareFacts {
    int physical_cores = 0, sockets = 0;
    uint64_t l1 = 0, l2 = 0, l3 = 0;  // bytes, all caches of that level added together
    bool virtualization = false;      // enabled in the firmware
    int ram_speed = 0;                // MT/s, as configured
    std::string ram_type;             // "DDR5", "LPDDR4" ...
    std::string ram_form;             // "DIMM", "SODIMM", ...
    int ram_slots = 0, ram_slots_used = 0;
    struct Disk {
        int index = 0;  // \\.\PhysicalDriveN, also the number in PhysicalDisk counter names
        std::string model, bus;  // bus: "NVMe", "SATA", "USB", ...
        bool ssd = false;
        uint64_t size = 0;
    };
    std::vector<Disk> disks;
};

HardwareFacts read_hardware_facts();

struct Sensor {
    std::string name;
    char kind = 'o';  // c cpu, g gpu, d disk, b board, o other
    double value = 0;
};

/// HWiNFO's shared memory, while HWiNFO runs and shares it.
class HwInfo {
public:
    ~HwInfo();
    /// False when HWiNFO isn't sharing right now. `cpu_temp` and `cpu_power` are only set
    /// when HWiNFO has them. `powers` (optional) gets every power reading in watts, by kind:
    /// s a power supply's input, g graphics, m memory, c processor, o other.
    bool read(std::vector<Sensor>& temps, std::vector<Sensor>& fans, double& cpu_temp, double& cpu_power,
              std::vector<Sensor>* powers = nullptr);
    void close();

private:
    void* mapping_ = nullptr;
    const uint8_t* view_ = nullptr;
    uint64_t retry_at_ = 0;
};

/// The disk's own temperature in °C, or a negative number.
double disk_temperature(int index);

}  // namespace hl
