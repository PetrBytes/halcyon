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
    public static let version = "2"
    public static let socketPath = "/var/run/\(label).sock"
    public static let installedBinaryPath = "/Library/PrivilegedHelperTools/\(label)"
    public static let installedPlistPath = "/Library/LaunchDaemons/\(label).plist"
    public static let heartbeatTimeout: TimeInterval = 15
    /// Fans go back to auto if any CPU/GPU sensor reaches this (°C).
    public static let overheatCelsius: Double = 100
}

public struct HelperRequest: Codable, Equatable, Sendable {
    public enum Command: String, Codable, Sendable {
        case ping, setTarget, setAuto, setAllAuto
    }
    public var cmd: Command
    public var fan: Int?
    public var rpm: Double?

    public init(cmd: Command, fan: Int? = nil, rpm: Double? = nil) {
        self.cmd = cmd; self.fan = fan; self.rpm = rpm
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
