import Foundation

/// Wire format between the app and the root helper.
///
/// Transport: Unix domain socket at `HelperProtocol.socketPath`. The client
/// connects, writes ONE JSON object followed by "\n", reads ONE JSON line back,
/// and disconnects. Any request (including "ping") counts as a heartbeat; if
/// the helper hears nothing for `HelperProtocol.heartbeatTimeout` seconds while
/// fans are manual, it puts every fan back to automatic.
public enum HelperProtocol {
    public static let label = "com.petrbytes.halcyon.helper"
    /// Helpers installed by earlier versions of the app (when it was called MacFanControl).
    /// install-helper.sh removes them so only one helper ever talks to the SMC.
    public static let legacyLabels = ["com.petrbytes.macfancontrol.helper"]
    /// Bump when the request/response format or helper behavior changes, so the
    /// app knows to reinstall the helper.
    public static let version = "4"
    public static let socketPath = "/var/run/\(label).sock"
    public static let installedBinaryPath = "/Library/PrivilegedHelperTools/\(label)"
    public static let installedPlistPath = "/Library/LaunchDaemons/\(label).plist"
    public static let heartbeatTimeout: TimeInterval = 15
    /// Every fan goes to full speed if a trusted CPU/GPU sensor stays at or above this (°C)
    /// for `overheatTicks` watchdog ticks, and stays there until it is 10 °C cooler.
    public static let overheatCelsius: Double = 100
    /// Watchdog ticks (2 s each) the overheat reading must hold before it trips.
    public static let overheatTicks = 3
    /// Keep Awake with the lid closed: the helper turns system sleep off (`pmset disablesleep`)
    /// for this long after each `setLidAwake` request, so the app renews it more often (every
    /// 30 s). If the app quits, crashes or hangs, the Mac can sleep again within this time.
    public static let lidAwakeLease: TimeInterval = 90
    /// Exists while the helper has system sleep turned off, so a helper that crashed or was
    /// killed turns it back on when it next starts, without touching a setting the user made.
    public static let sleepDisabledMarker = "/var/run/\(label).sleepdisabled"
}

/// When the helper's "keep awake with the lid closed" ends: `lidAwakeLease` after the last
/// renewal, or right away when the app says so.
public struct LidAwakeLease: Equatable, Sendable {
    public private(set) var until: Date?

    public init() {}

    public var isHeld: Bool { until != nil }

    /// Applies a `setLidAwake` request.
    public mutating func set(_ on: Bool, now: Date = Date()) {
        until = on ? now.addingTimeInterval(HelperProtocol.lidAwakeLease) : nil
    }

    /// True once the lease has run out; it is then dropped.
    public mutating func expire(now: Date = Date()) -> Bool {
        guard let until, now >= until else { return false }
        self.until = nil
        return true
    }
}

public struct HelperRequest: Codable, Equatable, Sendable {
    public enum Command: String, Codable, Sendable {
        case ping, setTarget, setAuto, setAllAuto
        /// Keep the Mac awake with the lid closed (`on` true, renewed every 30 s) or not.
        case setLidAwake
    }
    public var cmd: Command
    public var fan: Int?
    public var rpm: Double?
    public var on: Bool?

    public init(cmd: Command, fan: Int? = nil, rpm: Double? = nil, on: Bool? = nil) {
        self.cmd = cmd; self.fan = fan; self.rpm = rpm; self.on = on
    }
}

public struct HelperResponse: Codable, Equatable, Sendable {
    public var ok: Bool
    public var error: String?
    public var version: String?
    /// Fans the helper currently holds in manual mode.
    public var manualFans: [Int]?

    public init(ok: Bool, error: String? = nil, version: String? = HelperProtocol.version,
                manualFans: [Int]? = nil) {
        self.ok = ok; self.error = error; self.version = version; self.manualFans = manualFans
    }
}
