import Foundation

/// Finds and reads every temperature key in the SMC.
///
/// The first call enumerates all keys (there can be 1000+ on Apple Silicon)
/// and keeps the ones starting with "T" that hold a plausible temperature.
/// Later calls just re-read those keys.
public final class SensorReader {
    public let smc: SMCDevice
    private var keys: [String]?
    private let lock = NSLock()

    public init(smc: SMCDevice) { self.smc = smc }

    static func plausible(_ c: Double) -> Bool { c > 5 && c < 130 }

    public func temperatureKeys() -> [String] {
        lock.lock(); defer { lock.unlock() }
        if let k = keys { return k }
        var found: [String] = []
        let count = (try? smc.keyCount()) ?? 0
        for idx in 0..<count {
            guard let key = try? smc.key(at: idx), key.hasPrefix("T"),
                  let v = try? smc.read(key), let c = v.double, Self.plausible(c) else { continue }
            let t = v.info.type
            guard t == "flt " || t.hasPrefix("sp") || t.hasPrefix("fp") else { continue }
            found.append(key)
        }
        keys = found
        return found
    }

    // Sensors whose value has changed at least once since this reader started.
    // A real thermal sensor's reading wobbles in its low bits within seconds; a key that
    // holds the exact same value forever is a constant (limit, calibration value, unused
    // slot), not a temperature.
    private var firstValue: [String: Double] = [:]
    private var changed: Set<String> = []

    /// Real sensors plus virtual "hottest" sensors, sorted for display.
    ///
    /// Call it regularly (the app and helper do, every 1-2 s): reliability is learned over
    /// time. Right after startup every real sensor is still "unreliable" until its value
    /// first moves, which normally takes a few seconds.
    public func sensors() -> [Sensor] {
        var out: [Sensor] = []
        for key in temperatureKeys() {
            guard let c = try? smc.readDouble(key), c.isFinite else { continue }
            let d = describe(key)
            let believable = Self.plausible(c) && c >= SensorCatalog.minimumPlausible(for: d.group)
            out.append(Sensor(id: key, name: d.name, celsius: c, group: d.group,
                              isReliable: noteReading(key, c) && believable))
        }
        // Aggregates only use sensors we trust.
        out += SensorCatalog.virtualSensors(from: out.filter(\.isReliable))
        return SensorCatalog.sorted(out)
    }

    private var descriptions: [String: (name: String, group: SensorGroup)] = [:]
    private func describe(_ key: String) -> (name: String, group: SensorGroup) {
        lock.lock(); defer { lock.unlock() }
        if let d = descriptions[key] { return d }
        let d = SensorCatalog.describe(key: key)
        descriptions[key] = d
        return d
    }

    /// Records a reading; returns true once the key's value has ever changed.
    private func noteReading(_ key: String, _ c: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if changed.contains(key) { return true }
        guard let first = firstValue[key] else { firstValue[key] = c; return false }
        if c != first { changed.insert(key); return true }
        return false
    }

    /// Hottest trusted CPU/GPU reading, used by the helper's overheat failsafe.
    /// Reads only the CPU/GPU keys (the helper calls this every 2 s, so keep it light).
    public func hottestCPUorGPU() -> Double? {
        var hottest: Double?
        for key in temperatureKeys() {
            let d = describe(key)
            guard d.group == .cpu || d.group == .gpu,
                  let c = try? smc.readDouble(key), c.isFinite else { continue }
            guard noteReading(key, c), Self.plausible(c), c >= SensorCatalog.minimumPlausible(for: d.group) else { continue }
            hottest = max(hottest ?? c, c)
        }
        return hottest
    }
}
