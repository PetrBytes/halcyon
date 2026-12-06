import Foundation

/// Fake hardware for SwiftUI previews and for running the UI on a Mac without
/// installing the helper. Temperatures drift slowly; fan RPM eases toward the target.
public final class MockFanService: FanService {
    private var fans: [Fan]
    private var manualTarget: [Int: Double] = [:]
    private var tick = 0.0
    private let lock = NSLock()

    public init(fanCount: Int = 2) {
        fans = (0..<fanCount).map {
            Fan(id: $0, name: fanCount == 1 ? "Fan" : ($0 == 0 ? "Left fan" : "Right fan"),
                currentRPM: 1200, minRPM: 1200, maxRPM: 6000, targetRPM: 1200)
        }
    }

    public var canControlFans: Bool { true }

    public func listSensors() throws -> [Sensor] {
        lock.lock(); defer { lock.unlock() }
        tick += 1
        let wave = sin(tick / 20) * 15
        var s = [
            Sensor(id: "Tp01", name: "CPU Performance Core 1", celsius: 55 + wave, group: .cpu),
            Sensor(id: "Tp05", name: "CPU Performance Core 2", celsius: 58 + wave, group: .cpu),
            Sensor(id: "Te05", name: "CPU Efficiency Core 1", celsius: 45 + wave / 2, group: .cpu),
            Sensor(id: "Tg05", name: "GPU 1", celsius: 50 + wave, group: .gpu),
            Sensor(id: "TB1T", name: "Battery", celsius: 32, group: .battery),
            Sensor(id: "TaLP", name: "Airflow Left", celsius: 38, group: .ambient),
        ]
        s += SensorCatalog.virtualSensors(from: s)
        return SensorCatalog.sorted(s)
    }

    public func listFans() throws -> [Fan] {
        lock.lock(); defer { lock.unlock() }
        for i in fans.indices {
            let target = manualTarget[i] ?? 1800
            fans[i].targetRPM = target
            fans[i].currentRPM += (target - fans[i].currentRPM) * 0.3
            fans[i].isManual = manualTarget[i] != nil
        }
        return fans
    }

    public func setFanTarget(fanID: Int, rpm: Double) throws {
        lock.lock(); defer { lock.unlock() }
        guard let f = fans.first(where: { $0.id == fanID }) else { throw FanServiceError.unknownFan(fanID) }
        manualTarget[fanID] = min(max(rpm, f.minRPM), f.maxRPM)
    }

    public func setAuto(fanID: Int) throws {
        lock.lock(); defer { lock.unlock() }
        manualTarget[fanID] = nil
    }

    public func setAllAuto() throws {
        lock.lock(); defer { lock.unlock() }
        manualTarget.removeAll()
    }
}
