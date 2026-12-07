import AppKit
import FanControlCore
import HalcyonAudio
import SwiftUI

/// App entry point. Two scenes:
///  - a menu bar item (can be hidden in Settings) with a compact status popover,
///  - the main window with the full fan / curve / sensor / settings UI.
@main
struct HalcyonApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage(AppPreferences.showMenuBarIconKey) private var showMenuBarIcon = true

    init() {
        // Before any view reads a preference: bring settings over from MacFanControl.
        LegacyMigration.run()
    }

    var body: some Scene {
        Window("Halcyon", id: MainWindow.sceneID) {
            MainWindow(nav: appDelegate.nav)
                .environmentObject(appDelegate.model)
        }
        .defaultSize(width: 980, height: 640)
        .commands {
            // ⌘, opens Settings, ⌘1–⌘4 jump between pages (View menu).
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { AppDelegate.show(.settings) }.keyboardShortcut(",")
            }
            CommandGroup(before: .sidebar) {
                ForEach(Array(MainWindow.Page.allCases.enumerated()), id: \.element) { i, page in
                    Button(page.rawValue) { AppDelegate.show(page) }
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                }
                Divider()
            }
            CommandMenu("Fans") {
                Button("Boost: All Fans to Full Speed") { appDelegate.model.toggleBoost() }
                    .keyboardShortcut("b", modifiers: [.command, .shift])
                Button("Give All Fans Back to macOS") { appDelegate.model.setAllFansAuto() }
            }
        }

        // The paired Windows PC's live stats and mixer (⌥⌘P), and the Mac's mixer (⌥⌘M).
        Window("Remote PC", id: RemotePCWindow.sceneID) {
            RemotePCWindow()
        }
        .defaultSize(width: 1040, height: 720)
        .commands { LinkCommands() }

        Window("Mac Sound Mixer", id: MixerWindow.sceneID) {
            MixerWindow()
        }
        .defaultSize(width: 380, height: 480)
        .windowResizability(.contentMinSize)

        MenuBarExtra(isInserted: $showMenuBarIcon) {
            MenuBarView()
                .environmentObject(appDelegate.model)
                .themed(background: false)
        } label: {
            MenuBarLabel(state: appDelegate.model.menuBar)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Owns the model and handles launch / quit.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor lazy var model: AppModel = {
        let made = ServiceFactory.make()
        return AppModel(service: made.service, isMock: made.isMock,
                        installHelper: made.installHelper, uninstallHelper: made.uninstallHelper,
                        startupMessage: made.startupMessage)
    }()

    @MainActor let nav = Navigator()
    private var observers: [NSObjectProtocol] = []
    @MainActor static weak var shared: AppDelegate?
    private var updateTimer: Timer?

    @MainActor
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        Updater.cleanUpCaches()   // old update downloads, HTTP cache: nothing there is needed
        model.start()
        // Re-apply saved per-app volumes (does nothing if every app is at 100%).
        AudioMixer.shared.start()
        // Update check now (if due) and then once a day while running.
        model.updater.checkIfDue()
        updateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            MainActor.assumeIsolated { AppDelegate.shared?.model.updater.checkIfDue() }
        }
        // Keep the Dock icon in step with the main window and the user's preferences.
        let nc = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { note in
                let closing = note.name == NSWindow.willCloseNotification ? note.object as? NSWindow : nil
                MainActor.assumeIsolated { AppDelegate.updateActivationPolicy(closing: closing) }
            })
        }
        observers.append(nc.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                AppDelegate.updateActivationPolicy()
                ThemePreferences.apply()
                Format.fahrenheit = UserDefaults.standard.bool(forKey: Format.fahrenheitKey)
            }
        })
        AppDelegate.updateActivationPolicy()
        ThemePreferences.apply()
        // SwiftUI opens the main window at launch. Close it again if the user prefers
        // to start in the menu bar only (e.g. when launched at login).
        if !AppPreferences.showWindowAtLaunch {
            DispatchQueue.main.async {
                for window in NSApp.windows where window.identifier?.rawValue.contains(MainWindow.sceneID) == true {
                    window.close()
                }
            }
        }
    }

    @MainActor
    func applicationWillTerminate(_ notification: Notification) {
        // Always give fans back to macOS when we quit.
        model.shutdown()
        // Remove audio taps so no app is left muted.
        AudioMixer.shared.shutdown()
    }

    /// Closing the window keeps the app running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening the app again (Finder, Spotlight, Launchpad, Dock) while it is running
    /// brings the main window back. This is the way in when the menu bar icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { AppDelegate.showMainWindow() }
        return false
    }

    /// Set by the main window the first time it appears (SwiftUI's openWindow action), so the
    /// window can be reopened even when no menu bar icon or Dock icon exists.
    @MainActor static var openMainWindowAction: (() -> Void)?

    /// Opens the main window on a given page.
    @MainActor
    static func show(_ page: MainWindow.Page) {
        shared?.nav.go(page)
        showMainWindow()
    }

    @MainActor
    static func showMainWindow() {
        if let w = NSApp.windows.first(where: isMainWindow) {
            w.makeKeyAndOrderFront(nil)
        } else {
            openMainWindowAction?()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    static func isMainWindow(_ w: NSWindow) -> Bool {
        w.identifier?.rawValue.contains(MainWindow.sceneID) == true
    }

    /// Dock icon rules:
    ///  - "Hide from the Dock" on: never in the Dock;
    ///  - otherwise in the Dock while the main window is open, and always when the menu bar
    ///    icon is hidden (so there is a visible way back in).
    /// With both hidden the app runs in the background; opening it again from Applications,
    /// Spotlight or Launchpad shows the window (applicationShouldHandleReopen).
    @MainActor
    static func updateActivationPolicy(closing: NSWindow? = nil) {
        let windowOpen = NSApp.windows.contains { isMainWindow($0) && $0 !== closing && $0.isVisible }
        shared?.model.windowVisible = windowOpen
        let showDock = !AppPreferences.hideFromDock && (windowOpen || !AppPreferences.showMenuBarIcon)
        let policy: NSApplication.ActivationPolicy = showDock ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        if policy == .accessory, windowOpen {
            // Switching to accessory deactivates the app; keep the open window in front.
            DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
        }
    }
}

/// Small UserDefaults-backed preferences that are about the app, not about fan profiles.
enum AppPreferences {
    static let showWindowAtLaunchKey = "showWindowAtLaunch"
    static let menuBarShowsRPMKey = "menuBarShowsRPM"
    static let showMenuBarIconKey = "showMenuBarIcon"
    static let hideFromDockKey = "hideFromDock"

    static var showMenuBarIcon: Bool {
        UserDefaults.standard.object(forKey: showMenuBarIconKey) as? Bool ?? true
    }
    static var hideFromDock: Bool {
        UserDefaults.standard.object(forKey: hideFromDockKey) as? Bool ?? false
    }

    static var showWindowAtLaunch: Bool {
        UserDefaults.standard.object(forKey: showWindowAtLaunchKey) as? Bool ?? true
    }
}
