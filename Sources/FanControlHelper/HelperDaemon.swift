import Foundation
import Darwin
import FanControlCore

/// The root daemon. Holds the "desired" manual targets, applies them, and
/// enforces the safety rules described in docs/ARCHITECTURE.md.
final class HelperDaemon {
    let smc: AppleSMC
    let controller: FanController
    let sensors: SensorReader

    private let lock = NSLock()           // serializes all SMC writes and state
    private var targets: [Int: Double] = [:]
    private var lastContact = Date()
    private var overheatTripped = false
    /// Watchdog ticks in a row with a CPU/GPU sensor at or above `overheatCelsius`.
    private var overheatStreak = 0
    /// Keep Awake with the lid closed: system sleep is off while this is held.
    private var lidAwake = LidAwakeLease()

    init(smc: AppleSMC) {
        self.smc = smc
        controller = FanController(smc: smc)
        sensors = SensorReader(smc: smc)
    }

    func log(_ s: String) {
        let ts = ISO8601DateFormatter().string(from: Date())
        FileHandle.standardError.write(Data("[\(ts)] \(s)\n".utf8))
    }

    /// Keeps /var/log/halcyon-helper.log small: over 256 KB it is emptied at startup.
    /// (launchd holds stdout/stderr open in append mode, so truncating in place is safe.)
    private func trimLog() {
        let path = "/var/log/halcyon-helper.log"
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int,
              size > 256 * 1024 else { return }
        truncate(path, 0)
    }

    // MARK: Requests

    func handle(_ req: HelperRequest) -> HelperResponse {
        lock.lock(); defer { lock.unlock() }
        lastContact = Date()
        switch req.cmd {
        case .ping:
            return HelperResponse(ok: true, manualFans: targets.keys.sorted())
        case .setTarget:
            guard let fan = req.fan, let rpm = req.rpm, rpm.isFinite else {
                return HelperResponse(ok: false, error: "setTarget needs fan and rpm")
            }
            // Overheat: fans stay at full speed. A full-speed request is fine; anything lower waits.
            if overheatTripped, rpm < maxRPM(fan) - 50 {
                return HelperResponse(ok: false, error: overheatMessage)
            }
            do {
                try controller.setManual(fan, rpm: rpm)
                targets[fan] = rpm
                return HelperResponse(ok: true, manualFans: targets.keys.sorted())
            } catch {
                log("setTarget fan \(fan) \(rpm) failed: \(error)")
                return HelperResponse(ok: false, error: "\(error)")
            }
        case .setAuto:
            guard let fan = req.fan else { return HelperResponse(ok: false, error: "setAuto needs fan") }
            if overheatTripped, targets[fan] != nil {
                return HelperResponse(ok: false, error: overheatMessage)
            }
            targets[fan] = nil
            do {
                try controller.setAuto(fan)
                return HelperResponse(ok: true, manualFans: targets.keys.sorted())
            } catch {
                return HelperResponse(ok: false, error: "\(error)")
            }
        case .setLidAwake:
            guard let on = req.on else { return HelperResponse(ok: false, error: "setLidAwake needs on") }
            let was = lidAwake.isHeld
            lidAwake.set(on)
            if on != was, !setSleepDisabled(on) {
                lidAwake.set(false)
                return HelperResponse(ok: false, error: "pmset couldn't change sleep")
            }
            return HelperResponse(ok: true, manualFans: targets.keys.sorted())
        case .setAllAuto:
            targets.removeAll()
            let errs = controller.setAllAuto()
            return errs.isEmpty ? HelperResponse(ok: true, manualFans: [])
                                : HelperResponse(ok: false, error: errs.map { "\($0)" }.joined(separator: "; "))
        }
    }

    private var overheatMessage: String {
        "Overheat protection: a chip passed \(Int(HelperProtocol.overheatCelsius)) °C, so the fans stay at full speed until it cools below \(Int(HelperProtocol.overheatCelsius - 10)) °C"
    }

    /// The fan's top speed from the SMC.
    private func maxRPM(_ fan: Int) -> Double {
        (try? smc.readDouble("F\(fan)Mx")) ?? .infinity
    }

    /// Overheat: every fan to full speed. Under manual control, so macOS can't slow them
    /// while the chip is this hot. A fan that refuses goes back to automatic.
    private func allFansToFullSpeed() {
        for fan in controller.fans() {
            let rpm = fan.maxRPM
            do {
                try controller.setManual(fan.id, rpm: rpm)
                targets[fan.id] = rpm
            } catch {
                log("Fan \(fan.id) to full speed failed: \(error); leaving it automatic")
                targets[fan.id] = nil
                try? controller.setAuto(fan.id)
            }
        }
    }

    // MARK: Sleep (Keep Awake with the lid closed)

    /// Turns system sleep off or back on with `pmset disablesleep`, the only switch that keeps
    /// a Mac awake with its lid closed. A marker file records that Halcyon turned it off.
    @discardableResult
    private func setSleepDisabled(_ disabled: Bool) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["-a", "disablesleep", disabled ? "1" : "0"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
        } catch {
            log("pmset failed to start: \(error)")
            return false
        }
        guard p.terminationStatus == 0 else {
            log("pmset disablesleep \(disabled ? 1 : 0) exited with \(p.terminationStatus)")
            return false
        }
        let marker = HelperProtocol.sleepDisabledMarker
        if disabled {
            FileManager.default.createFile(atPath: marker, contents: nil)
        } else {
            unlink(marker)
        }
        log(disabled ? "Sleep off: Keep Awake with the lid closed" : "Sleep back on")
        return true
    }

    /// Turns sleep back on if Halcyon turned it off (a crash or kill left the marker behind).
    private func restoreSleepIfLeftOff() {
        if FileManager.default.fileExists(atPath: HelperProtocol.sleepDisabledMarker) {
            setSleepDisabled(false)
        }
    }

    // MARK: Watchdog (runs every 2 s)

    private func watchdogTick() {
        lock.lock(); defer { lock.unlock() }

        // Overheat failsafe: checked even when nothing is manual so the
        // "cooled down" condition can clear.
        // It must hold for a few ticks, so one bad reading (right after boot, say) can't trip it.
        let hottest = sensors.hottestCPUorGPU() ?? 0
        overheatStreak = hottest >= HelperProtocol.overheatCelsius ? overheatStreak + 1 : 0
        if !overheatTripped && overheatStreak >= HelperProtocol.overheatTicks {
            overheatTripped = true
            log("Overheat (\(hottest) °C): every fan to full speed")
            allFansToFullSpeed()
        } else if overheatTripped && hottest < HelperProtocol.overheatCelsius - 10 {
            overheatTripped = false
            log("Cooled down (\(hottest) °C): manual control allowed again")
        }

        // Keep Awake with the lid closed: the app stopped renewing, so let the Mac sleep.
        if lidAwake.expire() {
            log("Lid-closed Keep Awake wasn't renewed: turning sleep back on")
            setSleepDisabled(false)
        }

        guard !targets.isEmpty else { return }

        // Client went away: hand fans back.
        if Date().timeIntervalSince(lastContact) > HelperProtocol.heartbeatTimeout {
            log("No contact from app for \(Int(HelperProtocol.heartbeatTimeout)) s: returning all fans to automatic")
            targets.removeAll()
            controller.setAllAuto()
            return
        }

        // Re-apply: thermalmonitord (M3+) or sleep/wake may have taken a fan back.
        // Also re-write the target if the SMC's target drifted from ours.
        for (fan, rpm) in targets {
            let lostMode = !controller.isManual(fan)
            let tg = try? smc.readDouble("F\(fan)Tg")
            let mn = (try? smc.readDouble("F\(fan)Mn")) ?? 0
            let mx = (try? smc.readDouble("F\(fan)Mx")) ?? rpm
            let want = min(max(rpm, mn), mx)
            let drifted = tg.map { abs($0 - want) > 50 } ?? false
            guard lostMode || drifted else { continue }
            log("Fan \(fan) \(lostMode ? "left manual mode" : "target drifted"); re-applying \(Int(want)) RPM")
            do { try controller.setManual(fan, rpm: rpm) } catch { log("Re-apply failed: \(error)") }
        }
    }

    private func shutdown(_ why: String) -> Never {
        lock.lock()
        log("\(why): returning all fans to automatic")
        controller.setAllAuto()
        restoreSleepIfLeftOff()
        unlink(HelperProtocol.socketPath)
        exit(0)
    }

    // MARK: Main loop

    func run() -> Never {
        guard geteuid() == 0 else {
            FileHandle.standardError.write(Data("daemon must run as root\n".utf8))
            exit(1)
        }
        trimLog()
        log("Starting Halcyon helper v\(HelperProtocol.version)")
        // Clean slate in case a previous instance crashed with fans manual.
        controller.setAllAuto()
        restoreSleepIfLeftOff()

        // SIGTERM (launchctl bootout, shutdown) / SIGINT: restore auto, then exit.
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            src.setEventHandler { [unowned self] in self.shutdown("Signal \(sig)") }
            src.resume()
            signalSources.append(src)
        }
        signal(SIGPIPE, SIG_IGN)

        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [unowned self] in self.watchdogTick() }
        timer.resume()
        watchdogTimer = timer

        serve()
    }

    private var signalSources: [DispatchSourceSignal] = []
    private var watchdogTimer: DispatchSourceTimer?

    private func serve() -> Never {
        let path = HelperProtocol.socketPath
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { shutdown("socket() failed") }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() where i < buf.count - 1 { buf[i] = b }
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
        }
        guard bound == 0 else { shutdown("bind(\(path)) failed: errno \(errno)") }
        // Any local user may talk to the helper. Requests are limited to
        // setting fan speeds within the SMC's own min/max, and turning sleep off for a
        // 90 s lease (Keep Awake with the lid closed), with failsafes.
        chmod(path, 0o666)
        guard listen(fd, 8) == 0 else { shutdown("listen failed") }
        log("Listening on \(path)")

        while true {
            let client = accept(fd, nil, nil)
            if client < 0 { continue }
            Thread.detachNewThread { [unowned self] in self.serveClient(client) }
        }
    }

    private func serveClient(_ fd: Int32) {
        defer { close(fd) }
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        var line = Data()
        var byte: UInt8 = 0
        while line.count < 4096 {
            let n = read(fd, &byte, 1)
            if n <= 0 || byte == 0x0A { break }
            line.append(byte)
        }
        let resp: HelperResponse
        if let req = try? JSONDecoder().decode(HelperRequest.self, from: line) {
            resp = handle(req)
        } else {
            resp = HelperResponse(ok: false, error: "bad request")
        }
        guard var out = try? JSONEncoder().encode(resp) else { return }
        out.append(0x0A)
        out.withUnsafeBytes { buf in _ = write(fd, buf.baseAddress!, buf.count) }
    }
}
