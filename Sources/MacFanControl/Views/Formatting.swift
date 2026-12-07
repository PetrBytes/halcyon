import FanControlCore
import Foundation
import SwiftUI

enum Format {
    static func temp(_ c: Double?) -> String {
        guard let c else { return "--" }
        return String(format: "%.0f°C", c)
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
