import AppKit
import SwiftUI

/// Halcyon's colour tokens: every colour the app, the widgets and the PC session draw with,
/// so all of them look like one app. Use these instead of `.green`, `.orange` or `Color(red:)`.
///
/// They are defined in Display P3, the colour space of every Mac display since 2015, so the
/// blues and the orange reach a little past what sRGB can show; on an sRGB display they fall
/// back to the nearest colour. The status and data colours have a light-mode variant that keeps
/// enough contrast on white.
///
/// The app's themes (`AppTheme`) pick their accent and backdrop from here.
public enum Palette {
    // MARK: Kingfisher (the Halcyon theme)

    /// The night sky behind the Halcyon theme.
    public static let night = p3(0.027, 0.039, 0.078)
    /// The washed-out top of the night sky; widget washes.
    public static let navy = p3(0.050, 0.160, 0.370)
    /// The darkest wing blue.
    public static let deepBlue = p3(0.040, 0.320, 0.820)
    /// The wing blue: the Halcyon theme's accent (selection, switches, links).
    public static let wing = p3(0.090, 0.560, 0.960)
    /// The bright highlight on the wing: meters, icons in widgets.
    public static let cyan = p3(0.180, 0.830, 1.000)
    /// The kingfisher's teal back: the GPU in charts.
    public static let aqua = p3(0.200, 0.880, 0.790)
    /// The orange breast, top of the call-to-action gradient.
    public static let ember = p3(1.000, 0.600, 0.200)
    /// The deep orange, bottom of the call-to-action gradient.
    public static let flame = p3(0.960, 0.320, 0.090)

    // MARK: Midnight

    /// The Midnight theme's deep indigo background.
    public static let midnight = p3(0.059, 0.067, 0.137)
    /// The Midnight theme's accent: a soft periwinkle that reads well on the indigo.
    public static let periwinkle = p3(0.470, 0.500, 1.000)
    /// Its deep end, for gradients.
    public static let indigo = p3(0.310, 0.290, 0.900)
    /// Its light end, for gradients.
    public static let lilac = p3(0.640, 0.700, 1.000)

    // MARK: Status

    /// Fine: helper connected, cool, charging, verified.
    public static let good = dynamic(dark: (0.290, 0.870, 0.560), light: (0.090, 0.580, 0.290))
    /// Worth a look: warm, elevated memory pressure, slow ping.
    public static let caution = dynamic(dark: (1.000, 0.810, 0.270), light: (0.760, 0.520, 0.000))
    /// Needs attention: hot, helper missing, demo mode, a problem to fix.
    public static let warning = dynamic(dark: (1.000, 0.600, 0.220), light: (0.880, 0.400, 0.000))
    /// Act now: emergency temperature, critical pressure, destructive actions.
    public static let critical = dynamic(dark: (1.000, 0.370, 0.400), light: (0.840, 0.130, 0.180))

    // MARK: Data

    /// Incoming: download, disk reads.
    public static let incoming = dynamic(dark: (0.180, 0.830, 1.000), light: (0.000, 0.520, 0.800))
    /// Outgoing: upload, disk writes.
    public static let outgoing = dynamic(dark: (1.000, 0.600, 0.220), light: (0.880, 0.400, 0.000))
    /// The GPU, next to the CPU (which takes the theme's accent).
    public static let gpu = dynamic(dark: (0.200, 0.880, 0.790), light: (0.000, 0.560, 0.500))
    /// Memory, next to the CPU and GPU.
    public static let memory = dynamic(dark: (0.470, 0.640, 1.000), light: (0.180, 0.360, 0.860))
    /// Efficiency cores, next to the performance cores (which take the meter colour).
    public static let efficiency = dynamic(dark: (0.200, 0.880, 0.790), light: (0.000, 0.560, 0.500))

    /// Green when cool, then yellow, orange, red.
    public static func temperature(_ celsius: Double) -> Color {
        switch celsius {
        case ..<50: return good
        case ..<70: return caution
        case ..<85: return warning
        default: return critical
        }
    }

    // MARK: Building colours

    /// A fixed Display P3 colour.
    public static func p3(_ r: Double, _ g: Double, _ b: Double) -> Color {
        Color(.displayP3, red: r, green: g, blue: b)
    }

    /// The same, as an NSColor (window backgrounds, layers).
    public static func nsP3(_ r: Double, _ g: Double, _ b: Double, alpha: Double = 1) -> NSColor {
        NSColor(displayP3Red: r, green: g, blue: b, alpha: alpha)
    }

    /// A Display P3 colour with a variant for light mode.
    public static func dynamic(dark: (Double, Double, Double), light: (Double, Double, Double)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(displayP3Red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
}
