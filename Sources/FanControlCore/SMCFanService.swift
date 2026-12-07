#if canImport(IOKit)
import Foundation

/// The real `FanService`.
///
/// - Reads (sensors, fan RPM) go straight to the SMC; that works without root.
/// - Writes go to the root helper over its Unix socket. If this process is
///   itself root (e.g. the CLI under sudo), writes go to the SMC directly.
/// - While any fan is manual, a background heartbeat pings the helper every
///   5 s so its watchdog doesn't hand the fans back to the system.
public final class SMCFanService: FanService {
    public let smc: AppleSMC
    public let controller: FanController
    public let sensorReader: SensorReader
    public let client: HelperClient

    private let lock = NSLock()
    private var manual = Set<Int>()
    private var cachedReachable: (at: Date, ok: Bool)?
    private var heartbeat: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "SMCFanService.heartbeat")

    public init(client: HelperClient = HelperClient()) throws {
        smc = try AppleSMC()
        controller = FanController(smc: smc)
        sensorReader = SensorReader(smc: smc)
        self.client = client
    }

    deinit { heartbeat?.cancel() }

    public var isRoot: Bool { geteuid() == 0 }

    public var canControlFans: Bool {
        if isRoot { return true }
        lock.lock()
        if let c = cachedReachable, Date().timeIntervalSince(c.at) < 5 { lock.unlock(); return c.ok }
        lock.unlock()
        let ok = client.ping() == HelperProtocol.version
        lock.lock(); cachedReachable = (Date(), ok); lock.unlock()
        return ok
    }

    public func listSensors() throws -> [Sensor] { sensorReader.sensors() }

    public func listFans() throws -> [Fan] { controller.fans() }

    public func setFanTarget(fanID: Int, rpm: Double) throws {
        if isRoot {
            try controller.setManual(fanID, rpm: rpm)
        } else {
            _ = try client.send(HelperRequest(cmd: .setTarget, fan: fanID, rpm: rpm))
        }
        lock.lock(); manual.insert(fanID); lock.unlock()
        startHeartbeat()
    }

    public func setAuto(fanID: Int) throws {
        if isRoot {
            try controller.setAuto(fanID)
        } else {
            _ = try client.send(HelperRequest(cmd: .setAuto, fan: fanID))
        }
        lock.lock(); manual.remove(fanID); lock.unlock()
    }

    public func setAllAuto() throws {
        if isRoot {
            controller.setAllAuto()
        } else {
            _ = try client.send(HelperRequest(cmd: .setAllAuto))
        }
        lock.lock(); manual.removeAll(); lock.unlock()
    }

    private func startHeartbeat() {
        lock.lock(); defer { lock.unlock() }
        guard heartbeat == nil, !isRoot else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 5, repeating: 5)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock(); let active = !self.manual.isEmpty; self.lock.unlock()
            if active { _ = self.client.ping() }
        }
        t.resume()
        heartbeat = t
    }
}
#endif
