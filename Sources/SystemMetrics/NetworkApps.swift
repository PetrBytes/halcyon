import Foundation
import Observation

/// One app's share of the network over the last sample, bytes per second.
public struct NetworkAppUsage: Identifiable, Equatable, Sendable {
    public let pid: Int32
    public var id: Int32 { pid }
    public let name: String
    public let download: Double
    public let upload: Double

    public init(pid: Int32, name: String, download: Double, upload: Double) {
        self.pid = pid; self.name = name; self.download = download; self.upload = upload
    }

    public var total: Double { download + upload }
}

/// Which apps use the network right now, from macOS's own `nettop` (one short run every
/// three heartbeats, and only while something shows the list). Costs nothing otherwise.
@MainActor @Observable
public final class NetworkAppsMonitor: Monitor {
    public static let shared = NetworkAppsMonitor()
    @ObservationIgnored public let schedule = SampleSchedule(every: .seconds(3))

    /// Apps that moved data since the previous sample, busiest first.
    public private(set) var apps: [NetworkAppUsage] = []
    /// True once two samples were compared (tells "nothing" from "measuring").
    public private(set) var hasMeasured = false

    @ObservationIgnored private var last: (counters: [Int32: NettopParser.Row], at: UInt64)?

    private init() {
        schedule.onStart = { [weak self] in self?.last = nil }
        schedule.onStop = { [weak self] in
            self?.apps = []
            self?.hasMeasured = false
        }
        schedule.onTick = { [weak self] in await self?.refresh() }
    }

    private func refresh() async {
        let rows = await MetricsQueue.run { NettopParser.parse(NettopParser.run() ?? "") }
        let now = monotonicNanoseconds()
        let counters = Dictionary(rows.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        defer { last = (counters, now) }
        guard let last, now > last.at else { return }
        let seconds = Double(now - last.at) / 1e9
        var fresh: [NetworkAppUsage] = []
        for row in counters.values {
            guard let old = last.counters[row.pid], old.name == row.name else { continue }
            let down = row.bytesIn > old.bytesIn ? Double(row.bytesIn - old.bytesIn) / seconds : 0
            let up = row.bytesOut > old.bytesOut ? Double(row.bytesOut - old.bytesOut) / seconds : 0
            // Under 100 B/s is keep-alive chatter, not use.
            if down + up >= 100 { fresh.append(NetworkAppUsage(pid: row.pid, name: row.name, download: down, upload: up)) }
        }
        fresh.sort { $0.total != $1.total ? $0.total > $1.total : $0.pid < $1.pid }
        if fresh != apps { apps = fresh }
        if !hasMeasured { hasMeasured = true }
    }
}

/// Runs `nettop` once and reads its CSV: per process, the bytes in and out of its sockets.
public enum NettopParser {
    public struct Row: Equatable, Sendable {
        public let pid: Int32
        public let name: String
        public let bytesIn: UInt64
        public let bytesOut: UInt64
    }

    /// One snapshot, by process, raw numbers, no name lookups. Nil if it fails or hangs.
    static func run() -> String? {
        ProcessRunner.output("/usr/bin/nettop", ["-P", "-L", "1", "-n", "-x", "-J", "bytes_in,bytes_out"], timeout: 5)
    }

    /// Lines look like `12:00:01.123456,Safari.512,10240,2048,` after a `time,,bytes_in,bytes_out,` header.
    public static func parse(_ text: String) -> [Row] {
        var rows: [Row] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 4, fields[0] != "time" else { continue }
            let process = fields[1]
            guard let dot = process.lastIndex(of: "."),
                  let pid = Int32(process[process.index(after: dot)...]), pid > 0,
                  let bytesIn = UInt64(fields[2].trimmingCharacters(in: .whitespaces)),
                  let bytesOut = UInt64(fields[3].trimmingCharacters(in: .whitespaces)) else { continue }
            let name = String(process[..<dot])
            rows.append(Row(pid: pid, name: name.isEmpty ? "Process \(pid)" : name, bytesIn: bytesIn, bytesOut: bytesOut))
        }
        return rows
    }
}

/// The result of macOS's `networkQuality` test.
public struct SpeedTestResult: Equatable, Sendable {
    /// Bits per second.
    public let download: Double
    public let upload: Double
    /// Round trips per minute under load (Apple's "responsiveness"); higher is better.
    public let responsiveness: Double?
    /// Idle round trip in milliseconds.
    public let idleLatency: Double?
    public let date: Date

    public init(download: Double, upload: Double, responsiveness: Double?, idleLatency: Double?, date: Date) {
        self.download = download; self.upload = upload
        self.responsiveness = responsiveness; self.idleLatency = idleLatency; self.date = date
    }

    /// Reads `networkQuality -c` JSON.
    public static func parse(_ data: Data, date: Date = .now) -> SpeedTestResult? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        func number(_ key: String) -> Double? { (json[key] as? NSNumber)?.doubleValue }
        guard let down = number("dl_throughput"), let up = number("ul_throughput") else { return nil }
        return SpeedTestResult(download: down, upload: up,
                               responsiveness: number("responsiveness") ?? number("dl_responsiveness"),
                               idleLatency: number("base_rtt"), date: date)
    }
}

/// Measures the internet connection with macOS's built-in `networkQuality` (Apple's servers,
/// about 20 seconds). Runs only when asked, never on a timer.
@MainActor @Observable
public final class SpeedTest {
    public static let shared = SpeedTest()

    public private(set) var isRunning = false
    public private(set) var result: SpeedTestResult?
    public private(set) var failed = false

    private init() {}

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        failed = false
        Task {
            let output = await MetricsQueue.runDetached {
                ProcessRunner.data("/usr/bin/networkQuality", ["-c"], timeout: 60)
            }
            isRunning = false
            if let output, let fresh = SpeedTestResult.parse(output) {
                result = fresh
            } else {
                failed = true
            }
        }
    }
}

extension MetricsQueue {
    /// Like `run`, but on its own thread: for slow work (a 20-second test) that mustn't hold up
    /// the monitors' queue.
    static func runDetached<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: work()) }
        }
    }
}

/// Runs a command-line tool and collects what it prints, killing it after `timeout`.
enum ProcessRunner {
    static func output(_ path: String, _ arguments: [String], timeout: TimeInterval) -> String? {
        data(path, arguments, timeout: timeout).map { String(decoding: $0, as: UTF8.self) }
    }

    static func data(_ path: String, _ arguments: [String], timeout: TimeInterval) -> Data? {
        guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let killer = DispatchWorkItem { [process] in if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        return process.terminationStatus == 0 ? data : nil
    }
}
