import Dispatch
import Foundation

// SystemMetrics: live system monitors shared by the menu bar panel, the settings window and
// the widget overlay.
//
// Ground rules, so the app stays close to 0% CPU:
//  - A monitor samples only while something needs it. With every panel and widget closed,
//    nothing is scheduled at all.
//  - Every monitor runs off one shared one-second heartbeat, so the app wakes at most once a
//    second however many monitors are live (macOS can also coalesce it with other timers).
//  - Blocking system calls run on `MetricsQueue`, never on the main actor.
//  - Published values are assigned only when they change, so SwiftUI redraws only the
//    views that read them (monitors are `@Observable`).
//
// Units: usage is a fraction 0...1, sizes are bytes (UInt64), rates are bytes per second.
//
// Writing a monitor:
//
//     @MainActor @Observable
//     public final class DiskMonitor: Monitor {
//         public static let shared = DiskMonitor()
//         @ObservationIgnored public let schedule = SampleSchedule(every: .seconds(2))
//         public private(set) var volumes: [Volume] = []
//         private init() {
//             schedule.onTick = { [weak self] in await self?.refresh() }
//         }
//         private func refresh() async {
//             let fresh = await MetricsQueue.run { Self.readVolumes() }   // off the main actor
//             if fresh != volumes { volumes = fresh }
//         }
//     }
//
// Using one:
//
//     .task { await DiskMonitor.shared.demand() }      // SwiftUI: samples while the view is up
//     let sub = DiskMonitor.shared.subscribe()          // elsewhere: until sub.cancel() / release

/// A system monitor that samples only while something needs it.
@MainActor
public protocol Monitor: AnyObject {
    /// When and how often the monitor samples. Mark it `@ObservationIgnored`.
    var schedule: SampleSchedule { get }
}

extension Monitor {
    /// Keeps the monitor sampling for as long as the calling task runs, then lets it stop.
    /// Meant for SwiftUI's `.task { }`, which cancels the task when the view disappears.
    public func demand() async { await schedule.demand() }

    /// Keeps the monitor sampling until the subscription is cancelled or released.
    public func subscribe() -> MetricsSubscription { schedule.subscribe() }

    /// True while at least one view or subscription needs this monitor.
    public var isActive: Bool { schedule.isActive }
}

/// Counts who needs a monitor and calls `onTick` on the shared heartbeat while anyone does.
@MainActor
public final class SampleSchedule {
    /// Heartbeats (seconds) between samples.
    public let everyTicks: Int
    public private(set) var subscribers = 0
    /// Takes a sample. Runs on the main actor; move blocking work to `MetricsQueue.run`.
    /// A tick is skipped if the previous one is still running.
    public var onTick: (@MainActor () async -> Void)?
    /// Demand went from zero to one (before the first tick): reset rate baselines here.
    public var onStart: (@MainActor () -> Void)?
    /// Demand went back to zero: drop anything only needed while sampling.
    public var onStop: (@MainActor () -> Void)?

    private var phase = 0
    private var ticking = false

    /// `every` is rounded to whole seconds, minimum one.
    public init(every interval: Duration = .seconds(1)) {
        let c = interval.components
        let seconds = Double(c.seconds) + Double(c.attoseconds) / 1e18
        everyTicks = Swift.max(1, Int(seconds.rounded()))
    }

    public var isActive: Bool { subscribers > 0 }

    public func subscribe() -> MetricsSubscription {
        retain()
        return MetricsSubscription { [weak self] in self?.release() }
    }

    public func demand() async {
        retain()
        defer { release() }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3600))   // throws as soon as the task is cancelled
        }
    }

    /// Takes a sample now (if anyone is watching) instead of waiting for the next beat,
    /// e.g. right after the user changed something the monitor shows.
    public func sampleNow() {
        guard isActive else { return }
        fire()
    }

    private func retain() {
        subscribers += 1
        guard subscribers == 1 else { return }
        phase = 0
        onStart?()
        MetricsHeartbeat.shared.add(self)
        fire()   // a view that just opened shouldn't sit empty for a second
    }

    private func release() {
        guard subscribers > 0 else { return }
        subscribers -= 1
        guard subscribers == 0 else { return }
        MetricsHeartbeat.shared.remove(self)
        onStop?()
    }

    fileprivate func beat() {
        phase += 1
        guard phase >= everyTicks else { return }
        phase = 0
        fire()
    }

    private func fire() {
        guard !ticking, let onTick else { return }
        ticking = true
        Task { @MainActor in
            await onTick()
            self.ticking = false
        }
    }
}

/// Keeps a monitor sampling while you hold it. Call `cancel()`, or just let it go.
@MainActor
public final class MetricsSubscription {
    nonisolated(unsafe) private var onCancel: (@MainActor () -> Void)?

    init(_ onCancel: @escaping @MainActor () -> Void) {
        self.onCancel = onCancel
    }

    public func cancel() {
        let action = onCancel
        onCancel = nil
        action?()
    }

    deinit {
        if let action = onCancel {
            Task { @MainActor in action() }
        }
    }
}

/// The one timer behind every schedule. Runs only while at least one schedule is in demand.
@MainActor
final class MetricsHeartbeat {
    static let shared = MetricsHeartbeat()

    private var schedules: [ObjectIdentifier: SampleSchedule] = [:]
    private var timer: DispatchSourceTimer?

    var isRunning: Bool { timer != nil }

    func add(_ schedule: SampleSchedule) {
        schedules[ObjectIdentifier(schedule)] = schedule
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        // 10% leeway lets macOS line our wakeups up with other timers to save energy.
        t.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.beat() }
        }
        t.resume()
        timer = t
    }

    func remove(_ schedule: SampleSchedule) {
        schedules[ObjectIdentifier(schedule)] = nil
        if schedules.isEmpty {
            timer?.cancel()
            timer = nil
        }
    }

    private func beat() {
        for schedule in Array(schedules.values) { schedule.beat() }
    }
}

/// A serial background queue for blocking system calls (IOKit, sysctl, proc_*).
/// Serial on purpose: readers that keep state between samples need no locks.
public enum MetricsQueue {
    static let queue = DispatchQueue(label: "Halcyon.metrics", qos: .utility)

    /// Runs `work` on the metrics queue and returns its result to the caller's actor.
    public static func run<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }
}

/// Fixed-size history for sparklines: appends are O(1) and never reallocate once full.
public struct MetricHistory: Equatable, Sendable {
    public let capacity: Int
    private var storage: [Double] = []
    private var head = 0   // index of the oldest value once the buffer is full

    public init(capacity: Int = 60) {
        self.capacity = Swift.max(1, capacity)
        storage.reserveCapacity(self.capacity)
    }

    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }

    public mutating func append(_ value: Double) {
        if storage.count < capacity {
            storage.append(value)
        } else {
            storage[head] = value
            head = (head + 1) % capacity
        }
    }

    public mutating func removeAll() {
        storage.removeAll(keepingCapacity: true)
        head = 0
    }

    /// Oldest first.
    public var values: [Double] {
        storage.count < capacity ? storage : Array(storage[head...]) + storage[..<head]
    }

    public var last: Double? {
        storage.isEmpty ? nil : storage[(head + storage.count - 1) % storage.count]
    }

    /// Highest value currently in the history.
    public var peak: Double? { storage.max() }
}
