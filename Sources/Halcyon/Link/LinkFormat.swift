import Foundation
import HUDKit
import SwiftUI

/// Formatting for the PC window (sizes, rates, clocks), cheap enough to run every second.
enum LinkFormat {
    static func bytes(_ value: UInt64?) -> String {
        guard let value else { return "--" }
        let v = Double(value)
        switch v {
        case ..<1_024: return "\(value) B"
        case ..<1_048_576: return String(format: "%.0f KB", v / 1_024)
        case ..<1_073_741_824: return String(format: "%.0f MB", v / 1_048_576)
        case ..<1_099_511_627_776: return String(format: v < 10 * 1_073_741_824 ? "%.1f GB" : "%.0f GB", v / 1_073_741_824)
        default: return String(format: "%.1f TB", v / 1_099_511_627_776)
        }
    }

    /// Bytes per second.
    static func rate(_ value: Double?) -> String {
        guard let v = value else { return "--" }
        switch v {
        case ..<1_024: return String(format: "%.0f B/s", v)
        case ..<1_048_576: return String(format: "%.0f KB/s", v / 1_024)
        case ..<1_073_741_824: return String(format: "%.1f MB/s", v / 1_048_576)
        default: return String(format: "%.2f GB/s", v / 1_073_741_824)
        }
    }

    static func percent(_ fraction: Double?) -> String {
        guard let fraction else { return "--" }
        return String(format: "%.0f%%", fraction * 100)
    }

    static func clock(_ mhz: Double?) -> String? {
        guard let mhz, mhz > 0 else { return nil }
        return mhz >= 1000 ? String(format: "%.2f GHz", mhz / 1000) : String(format: "%.0f MHz", mhz)
    }

    static func watts(_ w: Double?) -> String? {
        guard let w, w > 0 else { return nil }
        return String(format: "%.0f W", w)
    }

    static func uptime(_ seconds: Double?) -> String? {
        guard let seconds, seconds > 0 else { return nil }
        let s = Int(seconds)
        let d = s / 86_400, h = (s % 86_400) / 3_600, m = (s % 3_600) / 60
        if d > 0 { return "up \(d)d \(h)h" }
        if h > 0 { return "up \(h)h \(m)m" }
        return "up \(m)m"
    }

    /// Green → red by load.
    static func loadColor(_ fraction: Double) -> Color {
        switch fraction {
        case ..<0.5: return Palette.good
        case ..<0.75: return Palette.caution
        case ..<0.9: return Palette.warning
        default: return Palette.critical
        }
    }
}
