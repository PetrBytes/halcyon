import Darwin
import Foundation
import IOKit
import Observation

/// One logical CPU core and how busy it was over the last sample.
public struct CoreUsage: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case performance, efficiency, unknown }
    public let id: Int
    public let kind: Kind
    /// 0...1
    public var usage: Double

    public init(id: Int, kind: Kind, usage: Double) {
        self.id = id; self.kind = kind; self.usage = usage
    }
}

/// Whole-machine and per-core CPU load from the kernel's tick counters (`host_processor_info`).
/// One sample costs a few microseconds.
@MainActor @Observable
public final class CPUMonitor: Monitor {
    public static let shared = CPUMonitor()
    @ObservationIgnored public let schedule = SampleSchedule(every: .seconds(1))

    /// Busy fraction of the whole CPU, 0...1 (user + system).
    public private(set) var usage: Double = 0
    public private(set) var user: Double = 0
    public private(set) var system: Double = 0
    /// `usage` over the last minute, one value per second (cleared when sampling restarts).
    public private(set) var history = MetricHistory(capacity: 60)
    /// Every logical core, performance cores and efficiency cores in the order macOS numbers them.
    public private(set) var cores: [CoreUsage]
    public let performanceCoreCount: Int
    public let efficiencyCoreCount: Int

    @ObservationIgnored private let reader = CPULoadReader()

    private init() {
        let kinds = CoreLayout.kinds()
        cores = kinds.enumerated().map { CoreUsage(id: $0.offset, kind: $0.element, usage: 0) }
        performanceCoreCount = kinds.filter { $0 == .performance }.count
        efficiencyCoreCount = kinds.filter { $0 == .efficiency }.count
        schedule.onStart = { [weak self] in self?.history.removeAll() }
        schedule.onTick = { [weak self] in await self?.refresh() }
    }

    private func refresh() async {
        let reader = self.reader
        guard let load = await MetricsQueue.run({ reader.sample() }) else { return }
        usage = load.total
        user = load.user
        system = load.system
        history.append(load.total)
        var next = cores
        if next.count != load.perCore.count {
            next = load.perCore.indices.map { CoreUsage(id: $0, kind: .unknown, usage: 0) }
        }
        for i in next.indices { next[i].usage = load.perCore[i] }
        if next != cores { cores = next }
    }
}

/// Reads per-core tick counters and turns two readings into load fractions.
/// Only used on `MetricsQueue`.
final class CPULoadReader: @unchecked Sendable {
    struct Load: Equatable {
        var total: Double
        var user: Double
        var system: Double
        var perCore: [Double]
    }

    private let host = mach_host_self()
    private var previous: [UInt32] = []
    private var previousAt: UInt64 = 0

    func sample() -> Load? {
        guard var current = Self.ticks(host) else { return nil }
        if previous.count != current.count || monotonicNanoseconds() &- previousAt > 3_000_000_000 {
            // No recent baseline (first sample, or the panel was closed): take a second reading
            // shortly after, so a panel that just opened shows a real number straight away.
            previous = current
            usleep(150_000)
            guard let again = Self.ticks(host) else { return nil }
            current = again
        }
        defer {
            previous = current
            previousAt = monotonicNanoseconds()
        }
        return Self.load(previous: previous, current: current)
    }

    /// Flattened (user, system, idle, nice) tick counts for every logical CPU.
    static func ticks(_ host: host_t) -> [UInt32]? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        let count = Int(cpuCount) * Int(CPU_STATE_MAX)
        guard count > 0, Int(infoCount) >= count else { return nil }
        return (0..<count).map { UInt32(bitPattern: info[$0]) }
    }

    /// Load between two tick snapshots. Counters are 32-bit and may wrap, hence `&-`.
    static func load(previous: [UInt32], current: [UInt32]) -> Load {
        let stride = Int(CPU_STATE_MAX)
        let coreCount = previous.count == current.count ? current.count / stride : 0
        var perCore = [Double](repeating: 0, count: coreCount)
        var user: UInt64 = 0, system: UInt64 = 0, idle: UInt64 = 0, nice: UInt64 = 0
        for core in 0..<coreCount {
            let b = core * stride
            let u = UInt64(current[b + Int(CPU_STATE_USER)] &- previous[b + Int(CPU_STATE_USER)])
            let s = UInt64(current[b + Int(CPU_STATE_SYSTEM)] &- previous[b + Int(CPU_STATE_SYSTEM)])
            let i = UInt64(current[b + Int(CPU_STATE_IDLE)] &- previous[b + Int(CPU_STATE_IDLE)])
            let n = UInt64(current[b + Int(CPU_STATE_NICE)] &- previous[b + Int(CPU_STATE_NICE)])
            let all = u + s + i + n
            perCore[core] = all > 0 ? Double(u + s + n) / Double(all) : 0
            user += u; system += s; idle += i; nice += n
        }
        let all = user + system + idle + nice
        guard all > 0 else { return Load(total: 0, user: 0, system: 0, perCore: perCore) }
        let userShare = Double(user + nice) / Double(all)
        let systemShare = Double(system) / Double(all)
        return Load(total: min(1, userShare + systemShare), user: userShare, system: systemShare, perCore: perCore)
    }
}

/// Which logical CPUs are performance cores and which are efficiency cores.
enum CoreLayout {
    static func kinds() -> [CoreUsage.Kind] {
        let count = Sysctl.integer("hw.ncpu") ?? ProcessInfo.processInfo.processorCount
        #if arch(arm64)
        if let kinds = deviceTreeKinds(), kinds.count == count { return kinds }
        let efficiency = Sysctl.integer("hw.perflevel1.logicalcpu") ?? 0
        let performance = Sysctl.integer("hw.perflevel0.logicalcpu") ?? 0
        if efficiency > 0, performance > 0, efficiency + performance == count {
            // Apple Silicon numbers its efficiency cluster first.
            return Array(repeating: .efficiency, count: efficiency) + Array(repeating: .performance, count: performance)
        }
        #endif
        return Array(repeating: .unknown, count: count)
    }

    /// Apple Silicon describes each core in the device tree (IODeviceTree:/cpus/cpuN) with its
    /// cluster type, "E" or "P".
    static func deviceTreeKinds() -> [CoreUsage.Kind]? {
        let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard cpus != 0 else { return nil }
        defer { IOObjectRelease(cpus) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(cpus, kIODeviceTreePlane, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var found: [(id: Int, kind: CoreUsage.Kind)] = []
        while true {
            let cpu = IOIteratorNext(iterator)
            guard cpu != 0 else { break }
            defer { IOObjectRelease(cpu) }
            let type = (IOKitUtil.property(cpu, "cluster-type") as? Data)
                .map { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let kind: CoreUsage.Kind = type == "E" ? .efficiency : type == "P" ? .performance : .unknown
            let logicalID = (IOKitUtil.property(cpu, "logical-cpu-id") as? Data)
                .flatMap { $0.count >= 4 ? Int($0.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }) : nil }
            let nameID = IOKitUtil.name(cpu).flatMap { $0.hasPrefix("cpu") ? Int($0.dropFirst(3)) : nil }
            if let id = logicalID ?? nameID { found.append((id, kind)) }
        }
        guard found.contains(where: { $0.kind != .unknown }) else { return nil }
        return found.sorted { $0.id < $1.id }.map(\.kind)
    }
}
