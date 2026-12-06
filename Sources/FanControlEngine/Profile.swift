import Foundation

/// What a single fan should do.
public enum FanMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Hand control back to macOS (the system's own fan logic).
    case auto
    /// Hold a fixed speed.
    case fixed
    /// Follow a temperature curve.
    case curve

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto (macOS)"
        case .fixed: return "Fixed speed"
        case .curve: return "Curve"
        }
    }
}

/// Per-fan settings inside a profile. Fans are matched by `fanKey` (the fan's ID as a string).
public struct FanSetting: Codable, Hashable, Sendable {
    public var fanKey: String
    public var mode: FanMode
    /// Used in `.fixed` mode, 0...100 of the fan's range.
    public var fixedPercent: Double
    /// Used in `.curve` mode.
    public var curveID: UUID?

    public init(fanKey: String, mode: FanMode = .auto, fixedPercent: Double = 50, curveID: UUID? = nil) {
        self.fanKey = fanKey
        self.mode = mode
        self.fixedPercent = fixedPercent
        self.curveID = curveID
    }
}

/// A complete, switchable set of curves and fan assignments ("Silent", "Gaming", ...).
public struct Profile: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var curves: [FanCurve]
    public var fans: [FanSetting]
    /// Safety net: if any sensor reaches this temperature, every controlled fan goes to 100 %.
    public var emergencyTemperature: Double

    public init(id: UUID = UUID(), name: String, curves: [FanCurve] = [], fans: [FanSetting] = [],
                emergencyTemperature: Double = 95) {
        self.id = id
        self.name = name
        self.curves = curves
        self.fans = fans
        self.emergencyTemperature = emergencyTemperature
    }

    public func setting(for fanKey: String) -> FanSetting {
        fans.first { $0.fanKey == fanKey } ?? FanSetting(fanKey: fanKey)
    }

    public mutating func updateSetting(_ setting: FanSetting) {
        if let i = fans.firstIndex(where: { $0.fanKey == setting.fanKey }) {
            fans[i] = setting
        } else {
            fans.append(setting)
        }
    }

    public func curve(id: UUID?) -> FanCurve? {
        guard let id else { return nil }
        return curves.first { $0.id == id }
    }

    /// A copy with fresh IDs (used by "Duplicate profile").
    public func duplicated(name: String) -> Profile {
        var idMap: [UUID: UUID] = [:]
        let newCurves = curves.map { c -> FanCurve in
            var copy = c
            copy.id = UUID()
            idMap[c.id] = copy.id
            return copy
        }
        let newFans = fans.map { f -> FanSetting in
            var copy = f
            if let old = f.curveID { copy.curveID = idMap[old] }
            return copy
        }
        return Profile(name: name, curves: newCurves, fans: newFans, emergencyTemperature: emergencyTemperature)
    }

    /// Every fan on Auto. Safe default for first launch.
    public static func makeDefault(name: String = "Default", sensorIDs: [String] = []) -> Profile {
        Profile(name: name, curves: [FanCurve.defaultCurve(name: "CPU curve", sensorIDs: sensorIDs)])
    }
}

/// Everything persisted to disk.
public struct ProfileLibrary: Codable, Hashable, Sendable {
    public var profiles: [Profile]
    public var activeProfileID: UUID?
    /// Seconds between control-loop updates.
    public var updateInterval: Double

    public init(profiles: [Profile] = [], activeProfileID: UUID? = nil, updateInterval: Double = 1) {
        self.profiles = profiles
        self.activeProfileID = activeProfileID
        self.updateInterval = updateInterval
    }

    public var activeProfile: Profile? {
        profiles.first { $0.id == activeProfileID } ?? profiles.first
    }

    public static func makeDefault(sensorIDs: [String] = []) -> ProfileLibrary {
        let p = Profile.makeDefault(sensorIDs: sensorIDs)
        return ProfileLibrary(profiles: [p], activeProfileID: p.id)
    }
}
