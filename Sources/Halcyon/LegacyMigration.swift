import Foundation

/// One-time move of settings from the app's previous name, MacFanControl
/// (bundle id com.petrbytes.macfancontrol). Profiles move in `ProfileStore.defaultStore()`,
/// and the old root helper is removed by install-helper.sh the next time the helper installs.
enum LegacyMigration {
    static let doneKey = "migratedFromMacFanControl"
    static let legacyDomain = "com.petrbytes.macfancontrol"

    /// Copies the old app's preferences (theme, menu bar and Dock choices, alerts, °F, ...)
    /// into Halcyon's own, once, without overwriting anything already set here.
    static func run(defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: doneKey) else { return }
        defaults.set(true, forKey: doneKey)
        guard let old = defaults.persistentDomain(forName: legacyDomain) else { return }
        for (key, value) in old where defaults.object(forKey: key) == nil && isAppSetting(key) {
            defaults.set(value, forKey: key)
        }
    }

    /// The old app's own settings, not the window, sidebar, toolbar and status item state
    /// AppKit and SwiftUI saved for its old layout: the redesigned window starts fresh.
    static func isAppSetting(_ key: String) -> Bool {
        !["NS", "Apple", "com.apple."].contains { key.hasPrefix($0) }
    }
}
