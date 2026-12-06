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

    public init(id: String, name: String, celsius: Double,
                group: SensorGroup = .other, isVirtual: Bool = false) {
        self.id = id; self.name = name; self.celsius = celsius
        self.group = group; self.isVirtual = isVirtual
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
