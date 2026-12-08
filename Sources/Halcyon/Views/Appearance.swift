import AppKit
import HUDKit
import SwiftUI

/// Light / Dark / follow the system, like System Settings › Appearance.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "Auto"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

/// What a dark theme paints behind every window, sidebar, title bar and panel.
struct ThemeCanvas {
    /// The flat colour (also the windows' own background, so title bars and glass sample it).
    var base: Color
    var nsBase: NSColor
    /// A soft glow of the accent at the top.
    var glow: Color
    /// A faint warm glow at the bottom right.
    var warmGlow: Color?
    /// The Halcyon night sky's stars.
    var stars = false
}

/// A colour theme: an accent colour plus, for the dark themes, a canvas of its own. Every view
/// takes its colours from the theme (`@Environment(\.appTheme)`) and `Palette`, never from a
/// hard-coded colour, so each theme reaches every page, panel and widget. Everything is a flat
/// fill or a gradient drawn once, so themes cost nothing at runtime. The Halcyon theme (the
/// default) is the app's own look: see `Brand` and `Backdrop`.
struct AppTheme: Identifiable, Equatable {
    let id: String
    let name: String
    /// nil = follow the accent colour chosen in System Settings.
    let accent: NSColor?
    /// Background wash strength (0 = none) for the light themes.
    let wash: Double
    /// Dark themes with their own canvas force Dark mode.
    var forcesDark = false
    var canvas: ThemeCanvas?
    /// Halcyon's own look: night sky with stars, orange calls to action.
    var branded = false
    /// Light and dark ends of the accent, for icon chips, meters and the call to action.
    var accentLight: Color?
    var accentDeep: Color?
    /// The widgets' colours.
    var hud = HUDAppearance.plain

    static let defaultID = "halcyon"

    static let all: [AppTheme] = [
        AppTheme(id: "halcyon", name: "Halcyon", accent: Brand.accent, wash: 0, forcesDark: true,
                 canvas: ThemeCanvas(base: Palette.night, nsBase: Palette.nsP3(0.027, 0.039, 0.078),
                                     glow: Palette.wing.opacity(0.24), warmGlow: Palette.ember.opacity(0.10),
                                     stars: true),
                 branded: true, accentLight: Palette.cyan, accentDeep: Palette.deepBlue, hud: .halcyon),
        AppTheme(id: "system", name: "System", accent: nil, wash: 0),
        AppTheme(id: "ocean", name: "Ocean", accent: .systemBlue, wash: 0.05),
        AppTheme(id: "lavender", name: "Lavender", accent: .systemPurple, wash: 0.05),
        AppTheme(id: "rose", name: "Rose", accent: .systemPink, wash: 0.05),
        AppTheme(id: "sunset", name: "Sunset", accent: .systemOrange, wash: 0.05),
        AppTheme(id: "forest", name: "Forest", accent: .systemGreen, wash: 0.05),
        AppTheme(id: "mint", name: "Mint", accent: .systemTeal, wash: 0.05),
        AppTheme(id: "graphite", name: "Graphite", accent: .systemGray, wash: 0.03),
        AppTheme(id: "midnight", name: "Midnight", accent: Palette.nsP3(0.470, 0.500, 1.000), wash: 0, forcesDark: true,
                 canvas: ThemeCanvas(base: Palette.midnight, nsBase: Palette.nsP3(0.059, 0.067, 0.137),
                                     glow: Palette.indigo.opacity(0.22), warmGlow: nil),
                 accentLight: Palette.lilac, accentDeep: Palette.indigo, hud: .midnight),
    ]

    static func named(_ id: String) -> AppTheme { all.first { $0.id == id } ?? all[0] }

    /// The current theme, from the saved choice.
    static var current: AppTheme { named(UserDefaults.standard.string(forKey: ThemePreferences.themeKey) ?? defaultID) }

    var accentColor: Color? { accent.map { Color(nsColor: $0) } }
    /// Swatch shown in Settings (the system accent for "System").
    var swatch: Color { accentColor ?? Color(nsColor: .controlAccentColor) }

    // MARK: Fills every view shares

    /// Icon chips (page headers, hero screens) and switched-on quick actions.
    var chipFill: AnyShapeStyle {
        if let light = accentLight, let deep = accentDeep, let accent = accentColor {
            return AnyShapeStyle(LinearGradient(colors: [light, accent, deep],
                                                startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        return AnyShapeStyle(Color.accentColor.gradient)
    }

    /// Meters that don't pick their own colour, left to right.
    var meterGradient: LinearGradient {
        if let light = accentLight, let accent = accentColor {
            return LinearGradient(colors: [accent, light], startPoint: .leading, endPoint: .trailing)
        }
        return LinearGradient(colors: [Color.accentColor.opacity(0.75), Color.accentColor],
                              startPoint: .leading, endPoint: .trailing)
    }

    /// The one call to action on a page: the kingfisher's orange under Halcyon, the accent
    /// otherwise (a gradient of it under the other dark themes).
    func ctaFill(opacity: Double = 1) -> AnyShapeStyle {
        if branded {
            return AnyShapeStyle(LinearGradient(colors: [Brand.ember.opacity(opacity), Brand.flame.opacity(opacity)],
                                                startPoint: .top, endPoint: .bottom))
        }
        if let light = accentLight, let accent = accentColor {
            return AnyShapeStyle(LinearGradient(colors: [light.opacity(opacity * 0.9), accent.opacity(opacity)],
                                                startPoint: .top, endPoint: .bottom))
        }
        return AnyShapeStyle(Color.accentColor.opacity(opacity))
    }

    /// Something switched on that is warm by nature (Boost): orange under Halcyon, otherwise
    /// the theme's call to action.
    var warmFill: AnyShapeStyle {
        branded ? AnyShapeStyle(Brand.emberGradient) : ctaFill()
    }

    static func == (a: AppTheme, b: AppTheme) -> Bool { a.id == b.id }
}

enum ThemePreferences {
    static let themeKey = "theme"
    static let appearanceKey = "appearance"

    static var theme: AppTheme { AppTheme.current }
    static var appearance: AppAppearance {
        AppAppearance(rawValue: UserDefaults.standard.string(forKey: appearanceKey) ?? "") ?? .system
    }

    /// Sets the whole app's light/dark appearance (windows and the menu bar popover).
    @MainActor
    static func apply() {
        let wanted: NSAppearance? = theme.forcesDark ? NSAppearance(named: .darkAqua) : {
            switch appearance {
            case .system: return nil
            case .light: return NSAppearance(named: .aqua)
            case .dark: return NSAppearance(named: .darkAqua)
            }
        }()
        if NSApp.appearance?.name != wanted?.name { NSApp.appearance = wanted }
    }
}

/// Applies the chosen theme's accent colour and background to a view tree.
struct ThemedModifier: ViewModifier {
    @AppStorage(ThemePreferences.themeKey) private var themeID = AppTheme.defaultID
    @AppStorage(Format.fahrenheitKey) private var fahrenheit = false
    var showsBackground = true

    func body(content: Content) -> some View {
        let theme = AppTheme.named(themeID)
        // Children format temperatures after this runs, so they see the new unit at once.
        let _ = { Format.fahrenheit = fahrenheit }()
        content
            // The background first, so the theme's environment below reaches it too.
            .background {
                if showsBackground {
                    WindowCanvasColor(color: theme.canvas?.nsBase)
                    if theme.canvas != nil {
                        Backdrop()
                    } else if theme.wash > 0, let a = theme.accentColor {
                        a.opacity(theme.wash).ignoresSafeArea()
                    }
                }
            }
            .accentColor(theme.accentColor)   // drives Color.accentColor in our own views
            .tint(theme.accentColor)          // drives standard controls (toggles, sliders)
            .environment(\.branded, theme.branded)
            .environment(\.appTheme, theme)
            .environment(\.hudAppearance, theme.hud)   // widget previews
    }
}

extension View {
    func themed(background: Bool = true) -> some View { modifier(ThemedModifier(showsBackground: background)) }
}

/// Gives the window the theme's canvas colour as its own background, so the title bar, the
/// sidebar's glass and the edges seen while resizing match the page instead of showing the
/// system's grey. Puts the system colour back when the theme has no canvas.
struct WindowCanvasColor: NSViewRepresentable {
    var color: NSColor?

    func makeNSView(context: Context) -> CanvasColorView { CanvasColorView() }

    func updateNSView(_ view: CanvasColorView, context: Context) {
        view.color = color
        view.apply()
    }

    final class CanvasColorView: NSView {
        var color: NSColor?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            guard let window else { return }
            let wanted = color ?? .windowBackgroundColor
            if window.backgroundColor != wanted { window.backgroundColor = wanted }
        }
    }
}

// MARK: - Settings pickers (styled after System Settings › Appearance)

/// Row of round colour swatches with the theme name under the selected one.
struct ThemePicker: View {
    @AppStorage(ThemePreferences.themeKey) private var themeID = AppTheme.defaultID
    @State private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ForEach(AppTheme.all) { t in
                    let selected = t.id == themeID
                    ZStack {
                        if t.id == "system" {
                            Circle().fill(AngularGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple, .pink, .red],
                                                          center: .center))
                        } else if t.branded {
                            // Night sky, wing blue, and a spark of the orange.
                            Circle().fill(LinearGradient(colors: [Brand.night, Brand.deepBlue, Brand.cyan],
                                                         startPoint: .bottomLeading, endPoint: .topTrailing))
                            Circle().fill(Brand.ember).frame(width: 6, height: 6).offset(x: 5, y: 5)
                        } else if let canvas = t.canvas {
                            Circle().fill(LinearGradient(colors: [canvas.base, t.swatch],
                                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                        } else {
                            Circle().fill(t.swatch)
                        }
                        if selected { Circle().fill(.white).frame(width: 7, height: 7) }
                    }
                    .frame(width: 22, height: 22)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
                    .padding(3)
                    .overlay(Circle().strokeBorder(selected ? t.swatch.opacity(0.6) : hovered == t.id ? Color.primary.opacity(0.2) : .clear,
                                                   lineWidth: 2))
                    .contentShape(Circle())
                    .onHover { h in hovered = h ? t.id : (hovered == t.id ? nil : hovered) }
                    .onTapGesture { themeID = t.id }
                    .help(t.name)
                    .accessibilityLabel(t.name)
                    .accessibilityAddTraits(.isButton)
                }
            }
            Text(AppTheme.named(hovered ?? themeID).name).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Auto / Light / Dark tiles with a tiny window preview, like System Settings.
struct AppearancePicker: View {
    @AppStorage(ThemePreferences.appearanceKey) private var appearance = AppAppearance.system.rawValue
    @AppStorage(ThemePreferences.themeKey) private var themeID = AppTheme.defaultID

    var body: some View {
        let forced = AppTheme.named(themeID).forcesDark
        HStack(spacing: 14) {
            ForEach(AppAppearance.allCases) { a in
                let selected = a.rawValue == appearance
                VStack(spacing: 6) {
                    preview(a)
                        .frame(width: 66, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: selected ? 2.5 : 1))
                    Text(a.title).font(.caption).foregroundStyle(selected ? .primary : .secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture { appearance = a.rawValue }
                .accessibilityLabel(a.title)
                .accessibilityAddTraits(.isButton)
            }
        }
        .disabled(forced)
        .opacity(forced ? 0.45 : 1)
        .help(forced ? "The \(AppTheme.named(themeID).name) theme is always dark." : "")
    }

    @ViewBuilder private func preview(_ a: AppAppearance) -> some View {
        switch a {
        case .light: mini(dark: false)
        case .dark: mini(dark: true)
        case .system:
            HStack(spacing: 0) { mini(dark: false); mini(dark: true) }
        }
    }

    private func mini(dark: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            (dark ? Color(white: 0.16) : Color(white: 0.93))
            RoundedRectangle(cornerRadius: 3).fill(dark ? Color(white: 0.28) : .white)
                .frame(width: 40, height: 24).offset(x: 14, y: 12)
            Capsule().fill(Color.accentColor).frame(width: 16, height: 4).offset(x: 20, y: 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
