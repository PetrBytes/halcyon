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

    /// Real sensors plus virtual "hottest" sensors, sorted for display.
    public func sensors() -> [Sensor] {
        var out: [Sensor] = []
        for key in temperatureKeys() {
            guard let c = try? smc.readDouble(key), c.isFinite else { continue }
            let d = SensorCatalog.describe(key: key)
            out.append(Sensor(id: key, name: d.name, celsius: c, group: d.group))
        }
        // Ignore glitchy readings (0 or absurd) in the aggregates.
        out += SensorCatalog.virtualSensors(from: out.filter { Self.plausible($0.celsius) })
        return SensorCatalog.sorted(out)
    }

    /// Hottest CPU/GPU reading, used by the helper's overheat failsafe.
    public func hottestCPUorGPU() -> Double? {
        sensors().filter { !$0.isVirtual && ($0.group == .cpu || $0.group == .gpu) && Self.plausible($0.celsius) }
            .map(\.celsius).max()
    }
}
