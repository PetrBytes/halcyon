import AppKit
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
///  - `HALCYON_DEBUG_PERF=1`: plays `PerfScenario`'s timeline of HUD and panel use, which
///    scripts/ci-perf.sh measures, and writes what is on screen to the log (`log(_:)`).
@MainActor
enum DebugHooks {
    /// Writes `log(_:)` lines to stderr, which the CI scripts keep.
    static let logging = ProcessInfo.processInfo.environment["HALCYON_DEBUG_PERF"] == "1"
    private static let launchedAt = ProcessInfo.processInfo.systemUptime

    /// One line in the app's log, stamped with seconds since launch, when a debug scenario is
    /// on. Costs nothing otherwise: the message isn't even built.
    static func log(_ message: @autoclosure () -> String) {
        guard logging else { return }
        let seconds = String(format: "%6.2f", ProcessInfo.processInfo.systemUptime - launchedAt)
        FileHandle.standardError.write(Data("[\(seconds) s] \(message())\n".utf8))
    }

    static func run() {
        _ = launchedAt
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
        if let scene = env["HALCYON_DEBUG_OPEN_WINDOW"], !scene.isEmpty {
            after(2) { WindowRouter.open(scene) }
        }
        if env["HALCYON_DEBUG_PERF"] == "1" {
            PerfScenario.run()
        }
    }

    static func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            MainActor.assumeIsolated { work() }
        }
    }

    /// Clicks Halcyon's own status item button.
    static func openPanel() {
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

/// A fixed timeline of HUD and menu bar panel use, so scripts/ci-perf.sh can measure what
/// each costs (CPU time of Halcyon, Control Center and the WindowServer per phase). Seconds
/// after launch:
///
///      0–10  idle: no window, panel or HUD
///     10–20  the HUD is shown
///     20–30  the HUD is toggled every 0.25 s, as when its shortcut is pressed over and over
///            (slow enough that each hide finishes fading out before the next show)
///     30–40  idle again
///     40–50  the menu bar panel is opened and closed every 0.3 s
///     50–60  idle again
@MainActor
enum PerfScenario {
    private static var panelClicks = 0

    static func run() {
        // The main window would cost something of its own; the phases are about the HUD and panel.
        DebugHooks.after(1) {
            for window in NSApp.windows where AppDelegate.isMainWindow(window) { window.orderOut(nil) }
            AppDelegate.updateActivationPolicy()
        }
        DebugHooks.after(10) { HUDController.shared.show() }
        DebugHooks.after(20) { repeatEvery(0.25, for: 9.95) { HUDController.shared.toggle() } }
        DebugHooks.after(30) { HUDController.shared.hide() }
        DebugHooks.after(40) {
            repeatEvery(0.3, for: 9.95) {
                panelClicks += 1
                DebugHooks.openPanel()
            }
        }
        DebugHooks.after(50.2) {
            // Close the panel if the clicks left it open.
            DebugHooks.log("panel clicks: \(panelClicks), panel on screen: \(MenuBarPanel.isOnScreen)")
            if MenuBarPanel.isOnScreen { DebugHooks.openPanel() }
        }
        // What should be on screen at the end of each phase, and what the app thinks is.
        for (seconds, phase) in [(2.0, "launched"), (9.5, "idle"), (19.5, "hud shown"), (31.0, "hud toggled"),
                                 (39.5, "idle after hud"), (52.0, "panel toggled"), (59.5, "idle after panel")] {
            DebugHooks.after(seconds) { report(phase) }
        }
    }

    /// Logs the model's visibility flags (any of them on makes every view that reads the model
    /// redraw each second) and the windows on screen.
    private static func report(_ phase: String) {
        guard let model = AppDelegate.shared?.model else { return }
        let windows = NSApp.windows.filter(\.isVisible).map { window in
            let id = window.identifier?.rawValue ?? "no id"
            let seen = window.occlusionState.contains(.visible) ? "visible" : "occluded"
            return "\(type(of: window)) (\(id), \(seen))"
        }
        DebugHooks.log("end of \(phase): window \(model.windowVisible), panel \(model.popoverVisible), "
                       + "hud \(model.hudVisible), ui \(model.uiVisible); HUD shown \(HUDController.shared.isVisible); "
                       + "windows on screen: \(windows.isEmpty ? "none" : windows.joined(separator: "; "))")
    }

    private static func repeatEvery(_ interval: TimeInterval, for duration: TimeInterval,
                                    _ action: @escaping @MainActor () -> Void) {
        let stopAt = Date().addingTimeInterval(duration)
        let timer = Timer(timeInterval: interval, repeats: true) { timer in
            MainActor.assumeIsolated {
                if Date() >= stopAt {
                    timer.invalidate()
                } else {
                    action()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }
}
