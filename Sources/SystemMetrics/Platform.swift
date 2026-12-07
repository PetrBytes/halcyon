import Darwin
import Foundation
import IOKit

// Small wrappers around sysctl and IOKit used by the monitors. All of them block briefly,
// so monitors call them from `MetricsQueue`.

enum Sysctl {
    /// An integer sysctl (32- or 64-bit), or nil if it doesn't exist on this Mac.
    static func integer(_ name: String) -> Int? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size == 4 || size == 8 else { return nil }
        var value: Int64 = 0
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return size == 4 ? Int(Int32(truncatingIfNeeded: value)) : Int(value)
    }

    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let text = String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        return text.isEmpty ? nil : text
    }

    /// A fixed-size C struct sysctl such as `kern.boottime` or `vm.swapusage`.
    static func value<T>(_ name: String, as _: T.Type, initial: T) -> T? {
        var value = initial
        var size = MemoryLayout<T>.size
        let ok = withUnsafeMutablePointer(to: &value) { sysctlbyname(name, $0, &size, nil, 0) == 0 }
        return ok && size == MemoryLayout<T>.size ? value : nil
    }
}

enum IOKitUtil {
    /// Calls `body` with each service matching `className`. Objects are released afterwards.
    static func forEachService(matching className: String, _ body: (io_service_t) -> Void) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS
        else { return }
        defer { IOObjectRelease(iterator) }
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            body(service)
            IOObjectRelease(service)
        }
    }

    static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    static func name(_ entry: io_registry_entry_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 128)   // io_name_t
        guard IORegistryEntryGetName(entry, &buffer) == KERN_SUCCESS else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The first ancestor in the IOService plane that is a `className` (retained, or 0).
    static func ancestor(of entry: io_registry_entry_t, conformingTo className: String) -> io_registry_entry_t {
        var current = entry
        IOObjectRetain(current)
        for _ in 0..<32 {
            var parent: io_registry_entry_t = 0
            let kr = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            IOObjectRelease(current)
            guard kr == KERN_SUCCESS, parent != 0 else { return 0 }
            if IOObjectConformsTo(parent, className) != 0 { return parent }
            current = parent
        }
        IOObjectRelease(current)
        return 0
    }
}

/// Converts mach_absolute_time ticks (as used by proc_pid_rusage) to nanoseconds.
/// The ratio is 1:1 on Intel and 125:3 on Apple Silicon.
struct MachTimebase: Sendable {
    let numer: UInt64
    let denom: UInt64

    static let current: MachTimebase = {
        var info = mach_timebase_info_data_t()
        guard mach_timebase_info(&info) == KERN_SUCCESS, info.denom != 0 else { return MachTimebase(numer: 1, denom: 1) }
        return MachTimebase(numer: UInt64(info.numer), denom: UInt64(info.denom))
    }()

    func nanoseconds(_ ticks: UInt64) -> UInt64 {
        numer == denom ? ticks : denom.dividingFullWidth(ticks.multipliedFullWidth(by: numer)).quotient
    }
}

/// Nanoseconds on a clock that doesn't jump with the wall clock.
func monotonicNanoseconds() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
