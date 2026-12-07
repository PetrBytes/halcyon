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

/// A colour theme: an accent colour (Apple's system palette) plus an optional soft wash
/// behind the pages. Everything is a flat fill, so themes cost nothing at runtime. The
/// Halcyon theme (the default) is the app's own look: see `Brand` and `Backdrop`.
struct AppTheme: Identifiable, Equatable {
    let id: String
    let name: String
    /// nil = follow the accent colour chosen in System Settings.
    let accent: NSColor?
    /// Background wash strength (0 = none).
    let wash: Double
    /// Midnight-style themes force Dark mode and use their own deep background.
    var forcesDark = false
    var background: Color?
    /// Halcyon's own look: night sky backdrop, orange calls to action, gradient meters.
    var branded = false

    static let defaultID = "halcyon"

    static let all: [AppTheme] = [
        AppTheme(id: "halcyon", name: "Halcyon", accent: Brand.accent, wash: 0, forcesDark: true,
                 background: Brand.night, branded: true),
        AppTheme(id: "system", name: "System", accent: nil, wash: 0),
        AppTheme(id: "ocean", name: "Ocean", accent: .systemBlue, wash: 0.05),
        AppTheme(id: "lavender", name: "Lavender", accent: .systemPurple, wash: 0.05),
        AppTheme(id: "rose", name: "Rose", accent: .systemPink, wash: 0.05),
        AppTheme(id: "sunset", name: "Sunset", accent: .systemOrange, wash: 0.05),
        AppTheme(id: "forest", name: "Forest", accent: .systemGreen, wash: 0.05),
        AppTheme(id: "mint", name: "Mint", accent: .systemTeal, wash: 0.05),
        AppTheme(id: "graphite", name: "Graphite", accent: .systemGray, wash: 0.03),
        AppTheme(id: "midnight", name: "Midnight", accent: .systemIndigo, wash: 0, forcesDark: true,
                 background: Color(red: 0.06, green: 0.07, blue: 0.14)),
    ]

    static func named(_ id: String) -> AppTheme { all.first { $0.id == id } ?? all[0] }

    /// The current theme, from the saved choice.
    static var current: AppTheme { named(UserDefaults.standard.string(forKey: ThemePreferences.themeKey) ?? defaultID) }

    var accentColor: Color? { accent.map { Color(nsColor: $0) } }
    /// Swatch shown in Settings (the system accent for "System").
    var swatch: Color { accentColor ?? Color(nsColor: .controlAccentColor) }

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
            .accentColor(theme.accentColor)   // drives Color.accentColor in our own views
            .tint(theme.accentColor)          // drives standard controls (toggles, sliders)
            .environment(\.branded, theme.branded)
            .environment(\.hudAppearance, theme.branded ? .halcyon : .plain)   // widget previews
            .background {
                if showsBackground {
                    if theme.branded {
                        Backdrop()
                    } else if let bg = theme.background {
                        bg.ignoresSafeArea()
                    } else if theme.wash > 0, let a = theme.accentColor {
                        a.opacity(theme.wash).ignoresSafeArea()
                    }
                }
            }
    }
}

extension View {
    func themed(background: Bool = true) -> some View { modifier(ThemedModifier(showsBackground: background)) }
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
                        } else if t.forcesDark {
                            Circle().fill(LinearGradient(colors: [Color(red: 0.06, green: 0.07, blue: 0.14), t.swatch],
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
