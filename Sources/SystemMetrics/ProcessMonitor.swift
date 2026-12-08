import Darwin
import Foundation
import Observation

/// One running process and what it used over the last sample.
public struct ProcessUsage: Identifiable, Equatable, Sendable {
    public let pid: Int32
    public var id: Int32 { pid }
    /// The app's name for an app's main process, otherwise the executable's file name.
    public let name: String
    /// Executable path, when readable.
    public let path: String?
    /// The .app bundle when this is an app's main executable (use it for the icon).
    public let bundleURL: URL?
    /// CPU time over the last interval as a fraction of one core: 1 = 100 %, like Activity Monitor
    /// (a busy multi-threaded process can go above 1).
    public let cpu: Double
    /// Physical memory footprint in bytes (Activity Monitor's Memory column).
    public let memory: UInt64
    /// Average power over the last interval in watts, from the kernel's energy estimate
    /// (Apple silicon; 0 where macOS doesn't keep one).
    public let energy: Double

    public init(pid: Int32, name: String, path: String?, bundleURL: URL?, cpu: Double, memory: UInt64,
                energy: Double = 0) {
        self.pid = pid; self.name = name; self.path = path; self.bundleURL = bundleURL
        self.cpu = cpu; self.memory = memory; self.energy = energy
    }
}

/// CPU and memory per process, like a small Activity Monitor.
///
/// Without root, macOS only shows a process's usage to the user who owns it, so this lists the
/// user's own processes (every app they run); system daemons are left out.
/// Samples every 2 seconds; one sample costs about a millisecond on a typical Mac.
@MainActor @Observable
public final class ProcessMonitor: Monitor {
    public enum Sort: String, Sendable, CaseIterable { case cpu, memory }

    public static let shared = ProcessMonitor()
    @ObservationIgnored public let schedule = SampleSchedule(every: .seconds(2))

    /// Every process that could be read in the last sample, in no particular order.
    public private(set) var processes: [ProcessUsage] = []
    /// How many rows `top` returns, and how it orders them.
    public var limit = 15
    public var sort: Sort = .cpu

    /// The busiest processes by `sort`, at most `limit`.
    public var top: [ProcessUsage] { top(limit, by: sort) }

    @ObservationIgnored private let reader = ProcessReader()

    private init() {
        schedule.onTick = { [weak self] in await self?.refresh() }
        schedule.onStop = { [weak self] in self?.processes = [] }
    }

    public func top(_ count: Int, by sort: Sort = .cpu) -> [ProcessUsage] {
        Self.ranked(processes, by: sort, count: count)
    }

    nonisolated static func ranked(_ list: [ProcessUsage], by sort: Sort, count: Int) -> [ProcessUsage] {
        let sorted: [ProcessUsage]
        switch sort {
        case .cpu:
            sorted = list.sorted { $0.cpu != $1.cpu ? $0.cpu > $1.cpu : $0.memory > $1.memory }
        case .memory:
            sorted = list.sorted { $0.memory != $1.memory ? $0.memory > $1.memory : $0.cpu > $1.cpu }
        }
        return Array(sorted.prefix(Swift.max(0, count)))
    }

    /// Asks a process to quit (SIGTERM), or ends it at once (SIGKILL) when `force` is set.
    /// Returns false if macOS refused (for example, a process owned by another user).
    /// For apps, `NSRunningApplication.terminate()` is kinder: it lets the app save first.
    @discardableResult
    nonisolated public static func terminate(pid: Int32, force: Bool = false) -> Bool {
        guard pid > 1, pid != getpid() else { return false }
        return kill(pid, force ? SIGKILL : SIGTERM) == 0
    }

    private func refresh() async {
        let reader = self.reader
        let fresh = await MetricsQueue.run { reader.sample() }
        // Nobody watching any more (stopped while this sample ran): keep the list empty.
        guard schedule.isActive else { return }
        if fresh != processes { processes = fresh }
    }
}

/// Walks the process table with proc_pid_rusage. Only used on `MetricsQueue`.
final class ProcessReader: @unchecked Sendable {
    private struct Known {
        let start: UInt64
        let name: String
        let path: String?
        let bundleURL: URL?
        var cpuTime: UInt64
        var energy: UInt64 = 0
    }

    private var known: [Int32: Known] = [:]
    private var lastPassAt: UInt64 = 0
    private let timebase = MachTimebase.current

    func sample() -> [ProcessUsage] {
        if lastPassAt == 0 || monotonicNanoseconds() &- lastPassAt > 10_000_000_000 {
            // No recent baseline: take one now and measure over a short interval instead.
            _ = pass()
            usleep(250_000)
        }
        return pass()
    }

    private func pass() -> [ProcessUsage] {
        let now = monotonicNanoseconds()
        let interval = lastPassAt == 0 ? 0 : now &- lastPassAt
        var seen: [Int32: Known] = [:]
        var result: [ProcessUsage] = []
        result.reserveCapacity(known.count)
        for pid in Self.allPIDs() where pid > 0 {
            var info = rusage_info_v6()
            let ok = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) == 0
                }
            }
            guard ok else { continue }   // another user's process (EPERM) or it just exited
            let cpuTime = timebase.nanoseconds(info.ri_user_time &+ info.ri_system_time)
            var entry: Known
            var delta: UInt64 = 0
            var energyDelta: UInt64 = 0
            if let old = known[pid], old.start == info.ri_proc_start_abstime {
                entry = old
                delta = cpuTime > old.cpuTime ? cpuTime - old.cpuTime : 0
                energyDelta = info.ri_energy_nj > old.energy ? info.ri_energy_nj - old.energy : 0
            } else {
                // New process (or a reused pid): describe it once, measure from the next pass.
                entry = Self.describe(pid: pid, start: info.ri_proc_start_abstime)
            }
            entry.cpuTime = cpuTime
            entry.energy = info.ri_energy_nj
            seen[pid] = entry
            let cpu = interval > 0 ? Double(delta) / Double(interval) : 0
            // Nanojoules over nanoseconds: watts.
            let watts = interval > 0 ? Double(energyDelta) / Double(interval) : 0
            result.append(ProcessUsage(pid: pid, name: entry.name, path: entry.path, bundleURL: entry.bundleURL,
                                       cpu: cpu, memory: info.ri_phys_footprint, energy: watts))
        }
        known = seen
        lastPassAt = now
        return result
    }

    static func allPIDs() -> [Int32] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard count > 0 else { return [] }
        return Array(pids.prefix(Swift.min(Int(count), pids.count)))
    }

    private static func describe(pid: Int32, start: UInt64) -> Known {
        var buffer = [UInt8](repeating: 0, count: 4096)   // PROC_PIDPATHINFO_MAXSIZE
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        let path = length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
        var name = path.map { ($0 as NSString).lastPathComponent } ?? ""
        if name.isEmpty {
            var short = [UInt8](repeating: 0, count: 256)
            if proc_name(pid, &short, UInt32(short.count)) > 0 {
                name = String(decoding: short.prefix { $0 != 0 }, as: UTF8.self)
            }
        }
        var bundle: URL?
        if let path, let app = appBundle(forMainExecutable: path) {
            bundle = app
            name = displayName(of: app)
        }
        return Known(start: start, name: name.isEmpty ? "Process \(pid)" : name, path: path,
                     bundleURL: bundle, cpuTime: 0)
    }

    /// "/Applications/Foo.app/Contents/MacOS/Foo" → /Applications/Foo.app. Nil for anything else
    /// (command-line tools, or helpers that merely live inside an app's folder).
    static func appBundle(forMainExecutable path: String) -> URL? {
        guard let range = path.range(of: ".app/Contents/MacOS/", options: .backwards),
              !path[range.upperBound...].contains("/") else { return nil }
        return URL(fileURLWithPath: String(path[..<range.lowerBound]) + ".app", isDirectory: true)
    }

    static func displayName(of bundle: URL) -> String {
        var name = FileManager.default.displayName(atPath: bundle.path)
        if name.hasSuffix(".app") { name.removeLast(4) }
        return name
    }
}
