import Foundation

/// Broad category of a temperature sensor, used for grouping in the UI and
/// for the "hottest CPU/GPU" virtual sensors.
public enum SensorGroup: String, Codable, CaseIterable, Sendable {
    case cpu, gpu, memory, storage, battery, ambient, other
}

/// One temperature reading. `id` is stable across launches (it is the SMC key,
/// e.g. "TC0P", or "virtual.cpu.max" for aggregate sensors), so curves can be
/// saved by sensor id.
public struct Sensor: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    public var celsius: Double
    public var group: SensorGroup
    /// True for computed sensors such as "CPU (hottest)".
    public var isVirtual: Bool
    /// False for keys that look like temperatures but aren't: their value has not changed
    /// since we started reading, or it is outside any plausible range. Many Apple Silicon
    /// Macs expose fixed limits/constants under "T" keys (e.g. Tf06 = 119 °C on an M2 Pro).
    /// Unreliable sensors are shown, but never count toward the "hottest" values or the
    /// emergency / overheat checks.
    public var isReliable: Bool

    public init(id: String, name: String, celsius: Double,
                group: SensorGroup = .other, isVirtual: Bool = false, isReliable: Bool = true) {
        self.id = id; self.name = name; self.celsius = celsius
        self.group = group; self.isVirtual = isVirtual; self.isReliable = isReliable
    }

    private enum CodingKeys: String, CodingKey { case id, name, celsius, group, isVirtual, isReliable }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        celsius = try c.decode(Double.self, forKey: .celsius)
        group = try c.decode(SensorGroup.self, forKey: .group)
        isVirtual = try c.decodeIfPresent(Bool.self, forKey: .isVirtual) ?? false
        isReliable = try c.decodeIfPresent(Bool.self, forKey: .isReliable) ?? true
    }
}

/// One fan. `id` is the SMC fan index (0, 1, ...).
public struct Fan: Identifiable, Hashable, Codable, Sendable {
    public var id: Int
    public var name: String
    public var currentRPM: Double
    public var minRPM: Double
    public var maxRPM: Double
    /// Target RPM the SMC is aiming for, if readable.
    public var targetRPM: Double?
    /// True when the fan is under manual (our) control rather than the system's.
    public var isManual: Bool

    public init(id: Int, name: String, currentRPM: Double, minRPM: Double, maxRPM: Double,
                targetRPM: Double? = nil, isManual: Bool = false) {
        self.id = id; self.name = name; self.currentRPM = currentRPM
        self.minRPM = minRPM; self.maxRPM = maxRPM
        self.targetRPM = targetRPM; self.isManual = isManual
    }
}

public enum FanServiceError: Error, LocalizedError, Equatable {
    /// The privileged helper is not installed or not running.
    case helperUnavailable
    /// No such fan index.
    case unknownFan(Int)
    /// SMC call failed (IOKit return code or SMC result byte).
    case smc(String)
    /// The helper answered with an error message.
    case helper(String)
    /// Not running on macOS / no SMC present.
    case unsupportedPlatform

    public var errorDescription: String? {
        switch self {
        case .helperUnavailable: return "The fan control helper is not installed or not running."
        case .unknownFan(let i): return "No fan with index \(i)."
        case .smc(let m): return "SMC error: \(m)"
        case .helper(let m): return "Helper error: \(m)"
        case .unsupportedPlatform: return "This Mac's SMC could not be opened."
        }
    }
}
