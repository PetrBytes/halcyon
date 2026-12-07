import Foundation
import IOKit
import Observation

/// GPU busy time, from the graphics driver's PerformanceStatistics in the I/O Registry
/// (the number Activity Monitor's GPU History shows).
@MainActor @Observable
public final class GPUMonitor: Monitor {
    public static let shared = GPUMonitor()
    @ObservationIgnored public let schedule = SampleSchedule(every: .seconds(1))

    /// Busy fraction 0...1 of the busiest GPU, or nil when the driver doesn't report it
    /// (some virtual machines and older Intel GPUs).
    public private(set) var usage: Double?
    /// `usage` over the last minute, one value per second.
    public private(set) var history = MetricHistory(capacity: 60)

    private init() {
        schedule.onStart = { [weak self] in self?.history.removeAll() }
        schedule.onTick = { [weak self] in await self?.refresh() }
    }

    private func refresh() async {
        let value = await MetricsQueue.run { GPUReader.utilization() }
        if value != usage { usage = value }
        if let value { history.append(value) }
    }
}

enum GPUReader {
    /// "Device Utilization %" on Apple Silicon and AMD, "GPU Activity(%)" on some Intel GPUs.
    static let keys = ["Device Utilization %", "GPU Activity(%)"]

    static func utilization() -> Double? {
        var best: Double?
        IOKitUtil.forEachService(matching: "IOAccelerator") { service in
            guard let stats = IOKitUtil.property(service, "PerformanceStatistics") as? [String: Any] else { return }
            for key in keys {
                guard let number = stats[key] as? NSNumber else { continue }
                best = Swift.max(best ?? 0, Swift.min(1, Swift.max(0, number.doubleValue / 100)))
                break
            }
        }
        return best
    }
}
