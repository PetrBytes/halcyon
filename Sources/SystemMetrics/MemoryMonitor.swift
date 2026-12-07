import Darwin
import Foundation
import Observation

/// The kernel's memory pressure level, as in Activity Monitor's Memory Pressure graph.
public enum MemoryPressure: Int, Sendable, Comparable {
    case normal = 1, warning = 2, critical = 4

    public static func < (a: MemoryPressure, b: MemoryPressure) -> Bool { a.rawValue < b.rawValue }
}

/// A memory snapshot in bytes, split the way Activity Monitor splits it.
public struct MemoryStats: Equatable, Sendable {
    public var total: UInt64 = 0
    /// Memory apps allocated themselves (anonymous, not purgeable).
    public var app: UInt64 = 0
    /// Kernel memory that can't be paged out or compressed.
    public var wired: UInt64 = 0
    /// Memory held by the compressor.
    public var compressed: UInt64 = 0
    /// File cache and purgeable memory: given back as soon as something needs it.
    public var cached: UInt64 = 0
    public var free: UInt64 = 0
    public var swapUsed: UInt64 = 0
    public var swapTotal: UInt64 = 0

    public init() {}

    /// "Memory Used" in Activity Monitor.
    public var used: UInt64 { app + wired + compressed }
    public var usedFraction: Double { total > 0 ? Swift.min(1, Double(used) / Double(total)) : 0 }

    /// Converts the kernel's page counters (HOST_VM_INFO64) into bytes.
    public static func from(_ vm: vm_statistics64, pageSize: UInt64, total: UInt64) -> MemoryStats {
        let internalPages = UInt64(vm.internal_page_count)
        let purgeable = UInt64(vm.purgeable_count)
        var s = MemoryStats()
        s.total = total
        s.app = (internalPages > purgeable ? internalPages - purgeable : 0) * pageSize
        s.wired = UInt64(vm.wire_count) * pageSize
        s.compressed = UInt64(vm.compressor_page_count) * pageSize
        s.cached = (UInt64(vm.external_page_count) + purgeable) * pageSize
        s.free = UInt64(vm.free_count) * pageSize
        return s
    }
}

/// Memory use and pressure. One sample is a single kernel call plus two sysctls.
@MainActor @Observable
public final class MemoryMonitor: Monitor {
    public static let shared = MemoryMonitor()
    @ObservationIgnored public let schedule = SampleSchedule(every: .seconds(1))

    public private(set) var stats = MemoryStats()
    public private(set) var pressure: MemoryPressure = .normal
    /// `usedFraction` over the last minute.
    public private(set) var history = MetricHistory(capacity: 60)

    public var total: UInt64 { stats.total }
    public var used: UInt64 { stats.used }
    public var app: UInt64 { stats.app }
    public var wired: UInt64 { stats.wired }
    public var compressed: UInt64 { stats.compressed }
    public var cached: UInt64 { stats.cached }
    public var swapUsed: UInt64 { stats.swapUsed }
    public var usedFraction: Double { stats.usedFraction }

    private init() {
        schedule.onStart = { [weak self] in self?.history.removeAll() }
        schedule.onTick = { [weak self] in await self?.refresh() }
    }

    private func refresh() async {
        guard let sample = await MetricsQueue.run({ MemoryReader.read() }) else { return }
        let (fresh, level) = sample
        if fresh != stats { stats = fresh }
        if level != pressure { pressure = level }
        history.append(fresh.usedFraction)
    }
}

enum MemoryReader {
    static let host = mach_host_self()
    static let total = UInt64(Sysctl.integer("hw.memsize") ?? 0)

    static func read() -> (MemoryStats, MemoryPressure)? {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &vm) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        var stats = MemoryStats.from(vm, pageSize: UInt64(vm_kernel_page_size), total: total)
        if let swap = Sysctl.value("vm.swapusage", as: xsw_usage.self, initial: xsw_usage()) {
            stats.swapUsed = swap.xsu_used
            stats.swapTotal = swap.xsu_total
        }
        // 1 normal, 2 warning, 4 critical.
        let level = Sysctl.integer("kern.memorystatus_vm_pressure_level") ?? 1
        let pressure: MemoryPressure = level >= 4 ? .critical : level >= 2 ? .warning : .normal
        return (stats, pressure)
    }
}
