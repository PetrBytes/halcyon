#ifndef HALCYON_CSMART_H
#define HALCYON_CSMART_H

#include <stdbool.h>
#include <stdint.h>

/// Health data from an NVMe drive's SMART / Health Information log (log page 02h).
/// The 128-bit counters are converted to double, which is exact far beyond any real drive.
typedef struct {
    uint8_t criticalWarning;       // 0 = no warnings (bit field, NVMe spec 5.14.1.2)
    int32_t temperatureKelvin;     // composite temperature, 0 if not reported
    uint8_t availableSpare;        // percent
    uint8_t availableSpareThreshold;
    uint8_t percentageUsed;        // wear estimate, can exceed 100
    double dataUnitsRead;          // units of 1000 x 512 bytes
    double dataUnitsWritten;
    double powerCycles;
    double powerOnHours;
    double unsafeShutdowns;
    double mediaErrors;
} HalcyonSMART;

/// Reads the SMART log of the NVMe drive behind a BSD disk name ("disk0", or any volume on it
/// such as "disk3s1s1"). Returns false if the disk is not NVMe or macOS won't hand out the data.
/// Blocking: call it off the main thread.
bool halcyon_read_nvme_smart(const char *bsdName, HalcyonSMART *out);

#endif
