import FanControlCore
import Foundation
import HUDKit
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
    case ..<50: return Palette.good
    case ..<70: return Palette.caution
    case ..<85: return Palette.warning
    default: return Palette.critical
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

// MARK: - System monitor formatting

extension Format {
    /// "13.4 GB", "512 MB". `binary` divides by 1024 like Activity Monitor does for memory;
    /// disks use 1000 like Finder.
    static func bytes(_ value: Double, binary: Bool = false) -> String {
        let base = binary ? 1024.0 : 1000.0
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var v = max(0, value)
        var i = 0
        while v >= base, i < units.count - 1 { v /= base; i += 1 }
        let decimals = i == 0 ? 0 : v < 10 ? 2 : v < 100 ? 1 : 0
        return String(format: "%.\(decimals)f %@", v, units[i])
    }

    static func bytes(_ value: UInt64, binary: Bool = false) -> String { bytes(Double(value), binary: binary) }

    /// Transfer speed: "14 MB/s".
    static func rate(_ bytesPerSecond: Double) -> String {
        bytesPerSecond < 1 ? "0 KB/s" : bytes(bytesPerSecond) + "/s"
    }

    /// Load 0...1 as "42%".
    static func load(_ fraction: Double) -> String { "\(Int((max(0, fraction) * 100).rounded()))%" }

    /// A process's CPU (fraction of one core) as Activity Monitor shows it: "75.2%", "0.1%", "312%".
    static func processCPU(_ fraction: Double) -> String {
        let p = max(0, fraction * 100)
        return p >= 100 ? "\(Int(p.rounded()))%" : String(format: "%.1f%%", p)
    }

    /// "78d 22h", "5h 12m", "14m".
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds) / 60)
        let days = minutes / 1440, hours = minutes / 60 % 24, mins = minutes % 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(mins)m" }
        return "\(mins)m"
    }

    /// Whole numbers with grouping: "2,504".
    static func count(_ n: Int) -> String { n.formatted(.number) }
}

/// Accent for normal load, orange when busy, red when maxed out.
func loadColor(_ fraction: Double) -> Color {
    fraction >= 0.9 ? Palette.critical : fraction >= 0.7 ? Palette.warning : .accentColor
}
