import AppKit
import HalcyonLink
import HUDKit

/// Launch-time hooks for CI's UI screenshots (scripts/ci-screenshots.sh). Each one is switched
/// on by an environment variable and does nothing otherwise.
///
///  - `HALCYON_DEBUG_ACTIVATE=1`: brings Halcyon to the front, as a launch from Finder would.
///  - `HALCYON_DEBUG_OPEN_PANEL=1`: opens the menu bar panel, as a click on the icon would.
///  - `HALCYON_DEBUG_REOPEN=1`: closes the main window like its close button, then opens it
///    again the way the menu bar, the Dock and Spotlight do. The window must come back whole.
///  - `HALCYON_DEBUG_HUD=1`: shows the widget overlay.
///  - `HALCYON_DEBUG_OPEN_WINDOW=<scene id>`: opens another window, e.g. `remote-pc` or `mixer`.
///  - `HALCYON_DEBUG_PC_SESSION=demo`: joins the PC session with a made-up PC (no network).
///    `customize` also opens the customise panel; `window` keeps it out of full screen.
@MainActor
enum DebugHooks {
    static func run() {
        let env = ProcessInfo.processInfo.environment
        if env["HALCYON_DEBUG_ACTIVATE"] == "1" {
            after(1) { NSApp.activate(ignoringOtherApps: true) }
        }
        if env["HALCYON_DEBUG_OPEN_PANEL"] == "1" {
            after(2) { openPanel() }
        }
        if env["HALCYON_DEBUG_REOPEN"] == "1" {
            after(3) {
                for window in NSApp.windows where AppDelegate.isMainWindow(window) && window.isVisible {
                    window.performClose(nil)
                }
                after(2) { AppDelegate.showMainWindow() }
            }
        }
        if env["HALCYON_DEBUG_HUD"] == "1" {
            after(2) { HUDController.shared.show() }
        }
        if let mode = env["HALCYON_DEBUG_PC_SESSION"], !mode.isEmpty {
            after(2) {
                LinkSession.shared.startDemo()
                if mode.contains("window") { PCSessionStore.shared.settings.fullScreen = false }
                PCSessionController.shared.join()
                if mode.contains("customize") { after(2) { PCSessionStore.shared.customizing = true } }
            }
        }
        if let scene = env["HALCYON_DEBUG_OPEN_WINDOW"], !scene.isEmpty {
            after(2) { WindowRouter.open(scene) }
        }
    }

    private static func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            MainActor.assumeIsolated { work() }
        }
    }

    /// Clicks Halcyon's own status item button.
    private static func openPanel() {
        for window in NSApp.windows {
            if let button = statusButton(in: window.contentView) {
                button.performClick(nil)
                return
            }
        }
        print("DebugHooks: no status item button found")
    }

    private static func statusButton(in view: NSView?) -> NSStatusBarButton? {
        guard let view else { return nil }
        if let button = view as? NSStatusBarButton { return button }
        for sub in view.subviews {
            if let button = statusButton(in: sub) { return button }
        }
        return nil
    }
}
