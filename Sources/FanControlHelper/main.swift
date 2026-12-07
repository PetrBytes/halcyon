// macfancontrol-helper
//
// Two jobs in one binary:
//   1. `macfancontrol-helper daemon`  run by launchd as root; serves the app.
//   2. debug CLI: `list`, `dump`, `set`, `auto`, `status` for testing on real hardware.
import Foundation
import FanControlCore

let usage = """
macfancontrol-helper: SMC fan helper for MacFanControl

Usage:
  macfancontrol-helper list               Show fans and temperature sensors
  macfancontrol-helper dump               Show every SMC key, type and raw value (for bug reports)
  macfancontrol-helper status             Ask the running daemon if it is alive
  sudo macfancontrol-helper set <fan> <rpm>   Manual RPM directly (no watchdog! run `auto` after)
  sudo macfancontrol-helper auto [fan]        Return fan(s) to automatic
  macfancontrol-helper daemon             Run the root daemon (launchd does this)
"""

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data((msg + "\n").utf8))
    exit(1)
}

func openSMC() -> AppleSMC {
    do { return try AppleSMC() } catch { fail("Could not open SMC: \(error)") }
}

let args = Array(CommandLine.arguments.dropFirst())

switch args.first ?? "help" {
case "daemon":
    HelperDaemon(smc: openSMC()).run()

case "list":
    let smc = openSMC()
    let fc = FanController(smc: smc)
    let fans = fc.fans()
    print("Fans (\(fans.count)):")
    for f in fans {
        print(String(format: "  [%d] %@  current %.0f  target %@  min %.0f  max %.0f  %@",
                     f.id, f.name, f.currentRPM, f.targetRPM.map { String(format: "%.0f", $0) } ?? "?",
                     f.minRPM, f.maxRPM, f.isManual ? "MANUAL" : "auto"))
    }
    if let mk = fc.modeKey(0) { print("  mode key: \(mk)") } else if fc.usesForceBits { print("  control via FS! bitmask (Intel)") }
    print("  Ftst present: \(smc.hasKey("Ftst"))")
    // Read twice so constant keys (not real temperatures) can be spotted.
    let reader = SensorReader(smc: smc)
    _ = reader.sensors()
    Thread.sleep(forTimeInterval: 3)
    print("Sensors ([static] = value did not change during a 3 s sample; the app ignores such keys for the hottest-sensor and emergency checks until they move):")
    for s in reader.sensors() {
        print(String(format: "  %-16@ %6.1f °C  %@%@", s.id, s.celsius, s.name, s.isReliable ? "" : "  [static]"))
    }

case "dump":
    let smc = openSMC()
    let n = (try? smc.keyCount()) ?? 0
    print("\(n) keys")
    for i in 0..<n {
        guard let k = try? smc.key(at: i) else { continue }
        if let v = try? smc.read(k) {
            print("\(k)  [\(v.info.type)] size \(v.info.size)  \(v.hex)  \(v.double.map { String($0) } ?? "")")
        } else if let info = try? smc.keyInfo(k) {
            print("\(k)  [\(info.type)] size \(info.size)  (unreadable)")
        }
    }

case "status":
    if let v = HelperClient().ping() { print("daemon running, version \(v)") } else { fail("daemon not reachable at \(HelperProtocol.socketPath)") }

case "set":
    guard args.count == 3, let fan = Int(args[1]), let rpm = Double(args[2]) else { fail(usage) }
    guard geteuid() == 0 else { fail("`set` needs root: run with sudo") }
    let fc = FanController(smc: openSMC())
    do {
        try fc.setManual(fan, rpm: rpm)
        print("Fan \(fan) set to \(Int(rpm)) RPM (clamped to min/max). Run `sudo macfancontrol-helper auto` to undo.")
        print("Note: on M3+ macOS may take the fan back after a while; the daemon re-applies it, this CLI does not.")
    } catch { fail("Failed: \(error)") }

case "auto":
    guard geteuid() == 0 else { fail("`auto` needs root: run with sudo") }
    let fc = FanController(smc: openSMC())
    if args.count >= 2, let fan = Int(args[1]) {
        do { try fc.setAuto(fan) } catch { fail("Failed: \(error)") }
    } else {
        let errs = fc.setAllAuto()
        if !errs.isEmpty { fail("Some fans failed: \(errs)") }
    }
    print("Automatic control restored.")

default:
    print(usage)
}
