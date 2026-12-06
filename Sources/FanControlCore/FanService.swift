import Foundation

/// The single interface the UI talks to. Calls are synchronous and may block
/// for a few milliseconds (or, for the first manual write on M3/M4, a few
/// seconds), so call them off the main thread.
///
/// Implementations:
///  - `SMCFanService`  real hardware: reads SMC directly, sends writes to the root helper.
///  - `MockFanService` fake fans/sensors for UI development and previews.
public protocol FanService: AnyObject {
    /// All temperature sensors with current values, including virtual
    /// "hottest CPU/GPU" sensors. Sorted by group, then name.
    func listSensors() throws -> [Sensor]
    /// All fans with current RPMs. Empty on fanless Macs.
    func listFans() throws -> [Fan]
    /// Put one fan into manual mode at `rpm` (clamped to the fan's min...max).
    func setFanTarget(fanID: Int, rpm: Double) throws
    /// Give one fan back to the system's automatic control.
    func setAuto(fanID: Int) throws
    /// Give every fan back to automatic control. Call on quit.
    func setAllAuto() throws
    /// True when writes can succeed (helper installed and reachable).
    var canControlFans: Bool { get }
}
