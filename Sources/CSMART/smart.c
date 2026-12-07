// NVMe SMART through IOKit's NVMe SMART user client (NVMeSMARTLib.plugin, the interface
// smartmontools uses). It is a COM-style CFPlugIn, which is why this lives in C, not Swift.
//
// Apple doesn't ship a public header for it, so the interface layout and UUIDs are declared
// here, as smartmontools does. If they ever change, QueryInterface fails and we report
// "not available" instead of crashing.

#include "CSMART.h"

#include <CoreFoundation/CoreFoundation.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <string.h>

typedef struct HalcyonNVMeSMARTInterface {
    IUNKNOWN_C_GUTS;
    UInt16 version;
    UInt16 revision;
    IOReturn (*SMARTReadData)(void *interface, void *smartLog);   // fills the 512-byte log 02h
    IOReturn (*GetIdentifyData)(void *interface, void *identify, unsigned int ns);
    IOReturn (*GetFieldCounters)(void *interface, char *counters);
    IOReturn (*ScheduleBGRefresh)(void *interface);
    IOReturn (*GetLogPage)(void *interface, void *data, unsigned int page, unsigned int dwords);
    IOReturn (*GetSystemCounters)(void *interface, char *buffer, unsigned int *size);
    IOReturn (*GetAlgorithmCounters)(void *interface, char *buffer, unsigned int *size);
} HalcyonNVMeSMARTInterface;

// AA0FA6F9-C2D6-457F-B10B-59A13253292F: listed under IOCFPlugInTypes on NVMe controllers.
#define HALCYON_NVME_SMART_CLIENT_TYPE CFUUIDGetConstantUUIDWithBytes(NULL, \
    0xAA, 0x0F, 0xA6, 0xF9, 0xC2, 0xD6, 0x45, 0x7F, 0xB1, 0x0B, 0x59, 0xA1, 0x32, 0x53, 0x29, 0x2F)
// CCD1DB19-FD9A-4DAF-BF95-12454B230AB6
#define HALCYON_NVME_SMART_INTERFACE CFUUIDGetConstantUUIDWithBytes(NULL, \
    0xCC, 0xD1, 0xDB, 0x19, 0xFD, 0x9A, 0x4D, 0xAF, 0xBF, 0x95, 0x12, 0x45, 0x4B, 0x23, 0x0A, 0xB6)

/// Little-endian 128-bit NVMe counter as a double.
static double le128(const uint8_t *bytes) {
    double value = 0;
    for (int i = 15; i >= 0; i--) value = value * 256.0 + (double)bytes[i];
    return value;
}

/// Walks up the IOService plane from a disk (or volume) to the NVMe device that offers SMART.
/// Returns a retained object or 0.
static io_service_t smart_capable_ancestor(io_service_t start) {
    io_service_t current = start;
    IOObjectRetain(current);
    for (int depth = 0; current && depth < 32; depth++) {
        CFTypeRef capable = IORegistryEntryCreateCFProperty(current, CFSTR("NVMe SMART Capable"),
                                                            kCFAllocatorDefault, 0);
        if (capable) {
            bool yes = CFGetTypeID(capable) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)capable);
            CFRelease(capable);
            if (yes) return current;
        }
        io_registry_entry_t parent = 0;
        kern_return_t kr = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent);
        IOObjectRelease(current);
        if (kr != KERN_SUCCESS) return 0;
        current = parent;
    }
    if (current) IOObjectRelease(current);
    return 0;
}

bool halcyon_read_nvme_smart(const char *bsdName, HalcyonSMART *out) {
    if (!bsdName || !out) return false;
    memset(out, 0, sizeof *out);

    CFMutableDictionaryRef match = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName);
    if (!match) return false;
    io_service_t media = IOServiceGetMatchingService(kIOMainPortDefault, match);   // consumes match
    if (!media) return false;
    io_service_t device = smart_capable_ancestor(media);
    IOObjectRelease(media);
    if (!device) return false;

    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    kern_return_t kr = IOCreatePlugInInterfaceForService(device, HALCYON_NVME_SMART_CLIENT_TYPE,
                                                         kIOCFPlugInInterfaceID, &plugin, &score);
    IOObjectRelease(device);
    if (kr != KERN_SUCCESS || !plugin) return false;

    HalcyonNVMeSMARTInterface **smart = NULL;
    HRESULT hr = (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(HALCYON_NVME_SMART_INTERFACE),
                                           (LPVOID *)&smart);
    bool ok = false;
    if (hr == S_OK && smart) {
        // The log page is 512 bytes, read here by the offsets in the NVMe specification.
        // The buffer is larger than needed in case a driver writes past the spec'd size.
        uint8_t log[1024] __attribute__((aligned(16)));
        memset(log, 0, sizeof log);
        if ((*smart)->SMARTReadData(smart, log) == kIOReturnSuccess) {
            const uint8_t *b = log;
            out->criticalWarning = b[0];
            out->temperatureKelvin = (int32_t)(b[1] | (b[2] << 8));
            out->availableSpare = b[3];
            out->availableSpareThreshold = b[4];
            out->percentageUsed = b[5];
            out->dataUnitsRead = le128(b + 32);
            out->dataUnitsWritten = le128(b + 48);
            out->powerCycles = le128(b + 112);
            out->powerOnHours = le128(b + 128);
            out->unsafeShutdowns = le128(b + 144);
            out->mediaErrors = le128(b + 160);
            ok = true;
        }
        (*smart)->Release(smart);
    }
    IODestroyPlugInInterface(plugin);
    return ok;
}
