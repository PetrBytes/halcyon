import FanControlCore
import Foundation
import SwiftUI

enum Format {
    static let fahrenheitKey = "useFahrenheit"
    /// Cached so formatting hundreds of readings doesn't hit UserDefaults each time.
    /// Refreshed by AppDelegate when preferences change.
    nonisolated(unsafe) static var fahrenheit = UserDefaults.standard.bool(forKey: fahrenheitKey)

    static func temp(_ c: Double?) -> String {
        guard let c else { return "--" }
        return fahrenheit ? String(format: "%.0f°F", c * 9 / 5 + 32) : String(format: "%.0f°C", c)
    }

    /// Whole degrees in the user's unit, without the unit (menu bar).
    static func degrees(_ c: Int) -> String {
        fahrenheit ? "\(Int((Double(c) * 9 / 5 + 32).rounded()))°F" : "\(c)°C"
    }

    /// A temperature difference (hysteresis) in the user's unit.
    static func tempDelta(_ c: Double) -> String {
        String(format: "%.1f %@", fahrenheit ? c * 9 / 5 : c, fahrenheit ? "°F" : "°C")
    }

    /// Temperature in the user's unit, for sliders and fields that work in °C internally.
    static func tempPrecise(_ c: Double, decimals: Int = 0) -> String {
        let v = fahrenheit ? c * 9 / 5 + 32 : c
        return String(format: "%.\(decimals)f %@", v, fahrenheit ? "°F" : "°C")
    }

    static func rpm(_ r: Double?) -> String {
        guard let r else { return "--" }
        return "\(Int(r.rounded())) rpm"
    }

    static func percent(_ p: Double?) -> String {
        guard let p else { return "--" }
        return String(format: "%.0f%%", p)
    }
}

/// Colour that goes from green (cool) to red (hot).
func temperatureColor(_ c: Double) -> Color {
    switch c {
    case ..<50: return .green
    case ..<70: return .yellow
    case ..<85: return .orange
    default: return .red
    }
}

extension SensorGroup {
    var displayName: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return "Memory"
        case .storage: return "Storage"
        case .battery: return "Battery"
        case .ambient: return "Ambient"
        case .other: return "Other"
        }
    }

    var symbol: String {
        switch self {
        case .cpu: return "cpu"
        case .gpu: return "rectangle.3.group"
        case .memory: return "memorychip"
        case .storage: return "internaldrive"
        case .battery: return "battery.75"
        case .ambient: return "thermometer.sun"
        case .other: return "thermometer"
        }
    }
}
