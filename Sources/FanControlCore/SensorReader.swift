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

    // A real thermal sensor's reading wobbles in its low bits every second or two. A key
    // that holds one value, or steps once (at boot, say) and then holds, is a limit,
    // calibration value or unused slot, not a temperature: on an M2 Pro `Tf06` reads a
    // constant 119 °C, and after a restart it can settle at another constant such as 98 °C.
    // So a key is trusted only while its recent readings show at least
    // `minimumDistinctReadings` different values.
    static let historyLength = 30
    static let minimumDistinctReadings = 3
    private var history: [String: [Double]] = [:]

    /// Real sensors plus virtual ones (CPU, hottest CPU/GPU/overall), sorted for display.
    ///
    /// Call it regularly (the app and helper do, every 1-2 s): reliability is learned over
    /// time. Right after startup every real sensor is still "unreliable" until its value
    /// has moved a couple of times, which normally takes a few seconds.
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
        out += SensorCatalog.virtualSensors(from: out.filter(\.isReliable), powerWatts: systemPowerWatts())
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

    /// Records a reading; returns true while the key's recent readings keep moving.
    private func noteReading(_ key: String, _ c: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var h = history[key, default: []]
        h.append(c)
        if h.count > Self.historyLength { h.removeFirst(h.count - Self.historyLength) }
        history[key] = h
        return Set(h).count >= Self.minimumDistinctReadings
    }

    /// What the whole Mac draws, in watts, from the SMC (`PSTR`), if this Mac has it.
    /// Used to lean the CPU temperature toward its hottest core under load.
    public func systemPowerWatts() -> Double? {
        guard let w = try? smc.readDouble("PSTR"), w.isFinite, w >= 0, w < 1000 else { return nil }
        return w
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
