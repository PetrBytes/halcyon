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
        for (key, value) in old where defaults.object(forKey: key) == nil
            && !key.hasPrefix("NSWindow Frame") && !key.hasPrefix("NSStatusItem") {
            defaults.set(value, forKey: key)
        }
    }
}
