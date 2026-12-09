import AppKit
import FanControlCore
import HalcyonAudio
import SwiftUI

/// App entry point. Scenes:
///  - a menu bar item (can be hidden in Settings) that opens the tabbed panel
///    (`StatusItemController`, outside the scenes),
///  - the main window: fan pages and every setting, in one searchable sidebar,
///  - the paired Windows PC's window and the Mac's own sound mixer (Halcyon Link).
@main
struct HalcyonApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // Before any view reads a preference: bring settings over from MacFanControl.
        LegacyMigration.run()
        // Before any view lists them (Settings › Widgets can be the first page shown).
        HUDSetup.registerWidgets()
        // Before any window makes a scroll view: thin scroll bars that appear only while scrolling.
        OverlayScrollers.install()
    }

    var body: some Scene {
        Window("Halcyon", id: MainWindow.sceneID) {
            MainWindow(nav: appDelegate.nav)
                .environmentObject(appDelegate.model)
        }
        .defaultSize(width: 980, height: 640)
        .commands {
            // ⌘, opens Settings, ⌘1–⌘3 jump to the fan pages (View menu).
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { AppDelegate.show(.general) }.keyboardShortcut(",")
            }
            CommandGroup(before: .sidebar) {
                ForEach(Array(SettingsPane.shortcutPanes.enumerated()), id: \.element) { i, pane in
                    Button(pane.title) { AppDelegate.show(pane) }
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
        HUDSetup.start(model: model)
        // The menu bar icon and its panel (AppKit: opening the panel only orders it in).
        StatusItemController.start(model: model)
        // Keep Awake's shortcut, and Keep Awake itself if it's set to start with the app.
        KeepAwake.shared.setUp()
        // The clipboard history and the quick menu: off until turned on in Settings.
        ClipboardHistory.shared.setUp()
        QuickMenu.shared.setUp(model: model)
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
                // Not from inside the write: a switch in Settings writes the value while
                // SwiftUI is still handling the click, and changing the activation policy
                // there reorders windows under SwiftUI's feet.
                AppDelegate.scheduleActivationPolicyUpdate()
                ThemePreferences.apply()
                Format.fahrenheit = UserDefaults.standard.bool(forKey: Format.fahrenheitKey)
                KeepAwake.shared.applySettings()
                ClipboardHistory.shared.applySettings()
                QuickMenu.shared.applySettings()
            }
        })
        AppDelegate.updateActivationPolicy()
        ThemePreferences.apply()
        // SwiftUI opens the main window at launch. Hide it again if the user prefers to start
        // in the menu bar only (e.g. when launched at login). Ordered out, not closed, so the
        // same window simply comes back when it's wanted.
        if !AppPreferences.showWindowAtLaunch {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    for window in NSApp.windows where AppDelegate.isMainWindow(window) {
                        window.orderOut(nil)
                        AppDelegate.launchHiddenWindow = window
                    }
                    AppDelegate.updateActivationPolicy()
                }
            }
        }
        DebugHooks.run()
    }

    @MainActor
    func applicationWillTerminate(_ notification: Notification) {
        // Always give fans back to macOS when we quit.
        model.shutdown()
        // Remove audio taps so no app is left muted.
        AudioMixer.shared.shutdown()
        // macOS would drop the power assertions anyway; release them right away.
        KeepAwake.shared.turnOff()
        KeepAwake.shared.finishPendingWork()
    }

    /// Closing the window keeps the app running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening the app again (Finder, Spotlight, Launchpad, Dock) while it is running
    /// brings the main window back. This is the way in when the menu bar icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { AppDelegate.showMainWindow() }
        return false
    }

    /// SwiftUI's openWindow action for the main window, set when the window appears
    /// (see `capturesOpenWindow()`).
    @MainActor static var openMainWindowAction: (() -> Void)?

    /// Opens the main window on a given page.
    @MainActor
    static func show(_ pane: SettingsPane) {
        shared?.nav.go(pane)
        showMainWindow()
    }

    /// Brings the main window to the front, opening it again if it was closed.
    ///
    /// A window the user closed comes back through SwiftUI (`openWindow`), which owns the
    /// window's scene; ordering the old NSWindow front is only the last resort.
    @MainActor
    static func showMainWindow() {
        let windows = NSApp.windows.filter(isMainWindow)
        if let open = windows.first(where: { $0.isVisible || $0.isMiniaturized }) {
            if open.isMiniaturized { open.deminiaturize(nil) }
            open.makeKeyAndOrderFront(nil)
        } else if let hidden = launchHiddenWindow, windows.contains(hidden) {
            // Hidden at launch, never closed: its content is intact.
            launchHiddenWindow = nil
            hidden.makeKeyAndOrderFront(nil)
        } else if let reopen = openMainWindowAction {
            reopen()
        } else if let open = WindowRouter.openWindow {
            open(id: MainWindow.sceneID)
        } else if let any = windows.first {
            any.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The main window when it was hidden at launch ("Show this window when Halcyon starts" off).
    @MainActor static weak var launchHiddenWindow: NSWindow?

    static func isMainWindow(_ w: NSWindow) -> Bool {
        w.identifier?.rawValue.contains(MainWindow.sceneID) == true
    }

    /// Dock icon rules:
    ///  - always when the menu bar icon is off or macOS doesn't show it, so there is always a
    ///    visible way back in: "Hide from the Dock" counts only while the menu bar icon shows;
    ///  - otherwise in the Dock while the main window is open, unless "Hide from the Dock" is on;
    ///  - always while a PC session is open: only a regular app can take a full-screen Space,
    ///    so an accessory app's session window couldn't enter full screen.
    @MainActor
    static func updateActivationPolicy(closing: NSWindow? = nil) {
        let windowOpen = NSApp.windows.contains { isMainWindow($0) && $0 !== closing && $0.isVisible }
        shared?.model.windowVisible = windowOpen
        let sessionOpen = PCSessionController.shared.isOpen
            && closing?.identifier?.rawValue != PCSessionController.windowID
        let menuBarIcon = AppPreferences.showMenuBarIcon && StatusItemController.shared?.isIconShown == true
        let showDock = sessionOpen || !menuBarIcon || (windowOpen && !AppPreferences.hideFromDock)
        let policy: NSApplication.ActivationPolicy = showDock ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        if policy == .accessory, windowOpen || sessionOpen {
            // Switching to accessory deactivates the app; keep the open window in front.
            DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
        }
    }
}

extension AppDelegate {
    @MainActor private static var policyUpdatePending = false

    /// `updateActivationPolicy()` on the next turn of the run loop, once for any number of
    /// calls before it: for settings changes, which arrive while SwiftUI handles a click.
    @MainActor
    static func scheduleActivationPolicyUpdate() {
        guard !policyUpdatePending else { return }
        policyUpdatePending = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                policyUpdatePending = false
                updateActivationPolicy()
            }
        }
    }
}

/// Hands SwiftUI's openWindow action to `AppDelegate.showMainWindow`, which runs outside any
/// view (menu commands, the Dock, Spotlight, widgets). Both the window and the menu bar panel
/// pass it on, so it is there even when the window was hidden before it ever appeared.
private struct OpenWindowCapture: ViewModifier {
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear {
            let open = openWindow
            AppDelegate.openMainWindowAction = { open(id: MainWindow.sceneID) }
        }
    }
}

extension View {
    func capturesOpenWindow() -> some View { modifier(OpenWindowCapture()) }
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
