import Foundation
import IOKit
import IOKit.ps
import Observation

/// The battery and power: charge, charging or not, time left, how many watts flow in or out
/// of the battery, what the whole Mac draws, the adapter, and the battery's health.
public struct PowerInfo: Equatable, Sendable {
    /// False on a Mac without a battery (then only `systemWatts` may be known).
    public var hasBattery = false
    /// 0...100
    public var percent: Int?
    public var isCharging = false
    public var isPluggedIn = false
    /// Minutes to empty on battery, or to full while charging; nil while macOS is still working it out.
    public var minutesLeft: Int?
    /// Into the battery (positive, charging) or out of it (negative), in watts.
    public var batteryWatts: Double?
    /// What the whole Mac takes from the adapter, in watts (Apple silicon laptops).
    public var systemWatts: Double?
    /// The adapter's rating in watts.
    public var adapterWatts: Int?
    public var cycleCount: Int?
    /// Full charge today as a share of the battery's design capacity, in percent.
    public var healthPercent: Int?
    /// °C
    public var temperature: Double?
    /// macOS's word for it: "Normal", or "Service Recommended".
    public var condition: String?

    public init() {}

    /// What the whole Mac draws right now, in watts: from the adapter when plugged in, else
    /// what flows out of the battery.
    public var drawWatts: Double? {
        if let systemWatts, systemWatts > 0 { return systemWatts }
        if let batteryWatts, batteryWatts < 0 { return -batteryWatts }
        return nil
    }
}

/// Reads the battery and power every 5 seconds while something shows them. Two cheap reads:
/// the power source list and the battery's registry entry.
@MainActor @Observable
public final class PowerMonitor: Monitor {
    public static let shared = PowerMonitor()
    @ObservationIgnored public let schedule = SampleSchedule(every: .seconds(5))

    public private(set) var info = PowerInfo()
    /// True after the first read (tells "no battery" from "not read yet").
    public private(set) var hasRead = false
    /// Battery charge 0...100, one point every 30 seconds while something watches (up to 2 hours).
    public private(set) var chargeHistory = MetricHistory(capacity: 240)
    /// What the Mac draws in watts (`PowerInfo.drawWatts`), one point per sample.
    public private(set) var drawHistory = MetricHistory(capacity: 60)

    /// Made-up readings for CI screenshots (`HALCYON_DEBUG_DEMO_METRICS`): the runner has no battery.
    @ObservationIgnored public var demo = false
    @ObservationIgnored private var chargeAt: UInt64 = 0
    @ObservationIgnored private var demoTick = 0

    private init() {
        schedule.onTick = { [weak self] in await self?.refresh() }
    }

    private func refresh() async {
        let fresh: PowerInfo
        if demo {
            fresh = Self.demoInfo(demoTick)
            demoTick += 1
        } else {
            fresh = await MetricsQueue.run { PowerReader.read() }
        }
        if fresh != info { info = fresh }
        if !hasRead { hasRead = true }
        if let watts = fresh.drawWatts { drawHistory.append(watts) }
        let now = monotonicNanoseconds()
        if let percent = fresh.percent, chargeHistory.isEmpty || now &- chargeAt >= 30_000_000_000 {
            chargeHistory.append(Double(percent))
            chargeAt = now
        }
    }

    private static func demoInfo(_ tick: Int) -> PowerInfo {
        var info = PowerInfo()
        info.hasBattery = true
        info.percent = 62
        info.minutesLeft = 204
        info.batteryWatts = -(9.5 + 3 * sin(Double(tick) / 2))
        info.cycleCount = 412
        info.healthPercent = 91
        info.temperature = 31.4
        info.condition = "Normal"
        return info
    }

    /// Fills the histories with a made-up past, for CI screenshots.
    public func startDemo() {
        demo = true
        chargeHistory.removeAll()
        drawHistory.removeAll()
        for i in 0..<120 { chargeHistory.append(Swift.max(62, 100 - Double(i) * 0.33)) }
        for i in 0..<60 { drawHistory.append(9 + 4 * abs(sin(Double(i) / 5)) + (i % 17 == 0 ? 12 : 0)) }
        chargeAt = monotonicNanoseconds()
    }
}

enum PowerReader {
    static func read() -> PowerInfo {
        var info = PowerInfo()
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for source in sources {
                guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                      description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
                info.hasBattery = true
                if let current = description[kIOPSCurrentCapacityKey] as? Int,
                   let max = description[kIOPSMaxCapacityKey] as? Int, max > 0 {
                    info.percent = Swift.min(100, Swift.max(0, current * 100 / max))
                }
                info.isCharging = description[kIOPSIsChargingKey] as? Bool ?? false
                info.isPluggedIn = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
                let minutes = info.isCharging ? description[kIOPSTimeToFullChargeKey] as? Int
                                              : description[kIOPSTimeToEmptyKey] as? Int
                if let minutes, minutes > 0 { info.minutesLeft = minutes }
                info.condition = description["BatteryHealthCondition"] as? String
                    ?? (description[kIOPSBatteryHealthKey] as? String).map { $0 == "Good" ? "Normal" : $0 }
            }
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return info }
        defer { IOObjectRelease(service) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let battery = props?.takeRetainedValue() as? [String: Any] else { return info }

        info.hasBattery = true
        info.cycleCount = number(battery["CycleCount"]).map(Int.init)
        if let design = number(battery["DesignCapacity"]), design > 0,
           let full = number(battery["AppleRawMaxCapacity"]) ?? number(battery["NominalChargeCapacity"]) {
            info.healthPercent = Int((full / design * 100).rounded())
        }
        if let raw = number(battery["Temperature"]), raw > 0 { info.temperature = raw / 100 }
        if let millivolts = number(battery["Voltage"]), let milliamps = number(battery["InstantAmperage"]) ?? number(battery["Amperage"]) {
            info.batteryWatts = millivolts * milliamps / 1_000_000
        }
        if let adapter = battery["AdapterDetails"] as? [String: Any], let watts = number(adapter["Watts"]), watts > 0 {
            info.adapterWatts = Int(watts)
        }
        if let telemetry = battery["PowerTelemetryData"] as? [String: Any],
           let milliwatts = number(telemetry["SystemPowerIn"]), milliwatts > 0 {
            info.systemWatts = milliwatts / 1000
        }
        return info
    }

    /// Registry numbers, including signed ones stored as large unsigned values.
    private static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber else { return nil }
        return Double(n.int64Value)
    }
}
