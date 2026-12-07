import Foundation

/// Fan reading and control logic on top of any `SMCDevice`.
///
/// Two families of Macs:
///
/// **Apple Silicon (M1...M5)**, keys per fan `i`:
///   F{i}Ac actual RPM, F{i}Mn min, F{i}Mx max, F{i}Tg target (all "flt "),
///   F{i}Md mode ("ui8 "): 0 = auto, 1 = manual, 3 = system (thermalmonitord).
///   On M5 the mode key is reported to be lowercase F{i}md.
///   On M3/M4, macOS's thermalmonitord holds the fans and refuses mode writes
///   (SMC result 0x82) until the diagnostic key "Ftst" is set to 1.
///
/// **Intel**, keys per fan `i`:
///   same Ac/Mn/Mx/Tg keys but "fpe2" fixed point, and instead of a mode key a
///   bitmask "FS! " where bit i = 1 forces fan i to its target.
///   (Some late Intel models also have F{i}Md; we prefer it when present.)
public final class FanController {
    public let smc: SMCDevice
    /// How long to keep retrying the mode write after setting Ftst (M3/M4).
    public var unlockTimeout: TimeInterval = 10
    public var unlockRetryInterval: TimeInterval = 0.1

    private var modeKeyCache: [Int: String?] = [:]
    /// True if we turned Ftst on and must turn it off when all fans are auto.
    private(set) var weSetFtst = false
    private var manualFans: Set<Int> = []

    public init(smc: SMCDevice) { self.smc = smc }

    // MARK: Reading

    public func fanCount() -> Int {
        Int((try? smc.readDouble("FNum")) ?? 0)
    }

    /// The per-fan mode key, if this Mac has one ("F0Md" or "F0md").
    public func modeKey(_ i: Int) -> String? {
        if let c = modeKeyCache[i] { return c }
        let k = ["F\(i)Md", "F\(i)md"].first { smc.hasKey($0) }
        modeKeyCache[i] = k
        return k
    }

    public var usesForceBits: Bool { modeKey(0) == nil && smc.hasKey("FS! ") }

    public func fans() -> [Fan] {
        let n = fanCount()
        return (0..<n).compactMap { i in
            guard let cur = try? smc.readDouble("F\(i)Ac") else { return nil }
            let mn = (try? smc.readDouble("F\(i)Mn")) ?? 0
            let mx = (try? smc.readDouble("F\(i)Mx")) ?? max(cur, 6000)
            let tg = try? smc.readDouble("F\(i)Tg")
            return Fan(id: i, name: fanName(i, count: n), currentRPM: cur, minRPM: mn, maxRPM: mx,
                       targetRPM: tg, isManual: isManual(i))
        }
    }

    public func isManual(_ i: Int) -> Bool {
        if let mk = modeKey(i) {
            return (try? smc.readDouble(mk)) == 1
        }
        if let mask = try? smc.readDouble("FS! ") {
            return (Int(mask) >> i) & 1 == 1
        }
        return false
    }

    func fanName(_ i: Int, count: Int) -> String {
        // Intel Macs have F{i}ID: a struct whose bytes 4..<16 are an ASCII name.
        if let v = try? smc.read("F\(i)ID"), v.bytes.count >= 16 {
            let name = String(decoding: v.bytes[4..<16].filter { $0 >= 0x20 && $0 < 0x7F }, as: UTF8.self)
                .trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { return name }
        }
        if count == 1 { return "Fan" }
        if count == 2 { return i == 0 ? "Left fan" : "Right fan" }
        return "Fan \(i + 1)"
    }

    // MARK: Control (needs root)

    /// Put fan `i` in manual mode at `rpm`, clamped to its min/max.
    public func setManual(_ i: Int, rpm: Double) throws {
        guard i >= 0, i < fanCount() else { throw FanServiceError.unknownFan(i) }
        let mn = (try? smc.readDouble("F\(i)Mn")) ?? 0
        let mx = (try? smc.readDouble("F\(i)Mx")) ?? rpm
        let target = min(max(rpm, mn), mx)

        if let mk = modeKey(i) {
            if (try? smc.readDouble(mk)) != 1 {
                try enterManualMode(i, modeKey: mk)
            }
        } else if smc.hasKey("FS! ") {
            let mask = Int((try? smc.readDouble("FS! ")) ?? 0)
            try smc.writeDouble("FS! ", Double(mask | (1 << i)))
        }
        try smc.writeDouble("F\(i)Tg", target)
        manualFans.insert(i)
    }

    private func enterManualMode(_ i: Int, modeKey mk: String) throws {
        do {
            try smc.writeDouble(mk, 1)
            return
        } catch {
            // M3/M4: thermalmonitord refuses. Use the Ftst unlock if available.
            guard smc.hasKey("Ftst") else { throw error }
        }
        try smc.writeDouble("Ftst", 1)
        weSetFtst = true
        let deadline = Date().addingTimeInterval(unlockTimeout)
        var lastError: Error = SMCError.result(key: mk, code: 0x82)
        repeat {
            do {
                try smc.writeDouble(mk, 1)
                return
            } catch { lastError = error }
            Thread.sleep(forTimeInterval: unlockRetryInterval)
        } while Date() < deadline
        throw lastError
    }

    /// Give fan `i` back to the system.
    public func setAuto(_ i: Int) throws {
        if let mk = modeKey(i) {
            try smc.writeDouble(mk, 0)
        } else if smc.hasKey("FS! ") {
            let mask = Int((try? smc.readDouble("FS! ")) ?? 0)
            try smc.writeDouble("FS! ", Double(mask & ~(1 << i)))
        }
        manualFans.remove(i)
        if manualFans.isEmpty { releaseFtst() }
    }

    /// Every fan back to automatic. Never throws: best effort on each fan.
    @discardableResult
    public func setAllAuto() -> [Error] {
        var errors: [Error] = []
        for i in 0..<fanCount() {
            do { try setAuto(i) } catch { errors.append(error) }
        }
        manualFans.removeAll()
        releaseFtst()
        return errors
    }

    private func releaseFtst() {
        // Clear Ftst if we set it, or if it's still set from a crashed previous run
        // and nothing is manual: that hands fans back to thermalmonitord.
        if weSetFtst || (try? smc.readDouble("Ftst")) == 1 {
            try? smc.writeDouble("Ftst", 0)
            weSetFtst = false
        }
    }

    /// Fans we have put in manual mode (as far as this process knows).
    public var fansInManualMode: Set<Int> { manualFans }
}
