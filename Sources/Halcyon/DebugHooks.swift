import AppKit
import HalcyonLink
import HUDKit
import SystemMetrics

/// Launch-time hooks for CI's UI screenshots (scripts/ci-screenshots.sh). Each one is switched
/// on by an environment variable and does nothing otherwise.
///
///  - `HALCYON_DEBUG_ACTIVATE=1`: brings Halcyon to the front, as a launch from Finder would.
///  - `HALCYON_DEBUG_OPEN_PANEL=1`: opens the menu bar panel, as a click on the icon would.
///  - `HALCYON_DEBUG_REOPEN=1`: closes the main window like its close button, then opens it
///    again the way the menu bar, the Dock and Spotlight do. The window must come back whole.
///  - `HALCYON_DEBUG_HUD=1`: shows the widget overlay.
///  - `HALCYON_DEBUG_HUD_WIDGETS=<id,id>`: shows only these widgets, with every feature on.
///  - `HALCYON_DEBUG_WIDGET=<id>`: opens that widget's row on the Widgets page
///    (`WidgetsSettingsPane.focusedWidget`).
///  - `HALCYON_DEBUG_DEMO_METRICS=1`: made-up battery, drive health and brightness, which the
///    CI runner doesn't have.
///  - `HALCYON_DEBUG_OPEN_WINDOW=<scene id>`: opens another window, e.g. `remote-pc` or `mixer`.
///  - `HALCYON_DEBUG_PC_SESSION=demo`: joins the PC session with a made-up PC (no network).
///    `customize` also opens the customise panel; `window` keeps it out of full screen.
///  - `HALCYON_DEBUG_DOCK=1`: turns "Hide from the Dock" on at 3 s with the window open, closes
///    the window at 5 s, opens it again at 7 s, and logs the Dock and menu bar state each time.
///    There must always be a Dock icon or a menu bar icon, and Halcyon must not crash.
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
        if env["HALCYON_DEBUG_DEMO_METRICS"] == "1" {
            PowerMonitor.shared.startDemo()
            DiskMonitor.shared.demo = true
            DisplayMonitor.shared.demo = true
        }
        if let list = env["HALCYON_DEBUG_HUD_WIDGETS"], !list.isEmpty {
            let ids = Set(list.split(separator: ",").map(String.init))
            let store = HUDStore.shared
            for kind in WidgetRegistry.shared.kinds {
                store.setEnabled(kind.id, ids.contains(kind.id))
                guard ids.contains(kind.id) else { continue }
                for feature in kind.info.features { store.setFeature(feature.id, on: true, widget: kind.id) }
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
                after(5) {
                    NSLog("PC session: full screen %@, activation policy %d",
                          PCSessionController.shared.isFullScreen ? "yes" : "no", NSApp.activationPolicy().rawValue)
                    // The icon Command-Tab and the Dock show while the session is open.
                    if let path = env["HALCYON_DEBUG_ICON_OUT"], let tiff = NSApp.applicationIconImage.tiffRepresentation,
                       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: path))
                    }
                }
                if mode.contains("customize") { after(2) { PCSessionStore.shared.customizing = true } }
                // A device page, e.g. "cpu" or "disk-1", optionally following one thing on it.
                if let name = env["HALCYON_DEBUG_PC_SESSION_PAGE"], let page = SessionPage(debugName: name) {
                    after(2) {
                        PCSessionStore.shared.focus = env["HALCYON_DEBUG_PC_SESSION_FOCUS"]
                        PCSessionStore.shared.open(page)
                    }
                }
            }
        }
        if let scene = env["HALCYON_DEBUG_OPEN_WINDOW"], !scene.isEmpty {
            after(2) { WindowRouter.open(scene) }
        }
        if env["HALCYON_DEBUG_DOCK"] == "1" {
            after(1) { dockState("at launch") }
            after(3) {
                UserDefaults.standard.set(true, forKey: AppPreferences.hideFromDockKey)
                dockState("hide from Dock turned on")
                after(0.5) { dockState("0.5 s later") }
            }
            after(5) {
                for window in NSApp.windows where AppDelegate.isMainWindow(window) && window.isVisible {
                    window.performClose(nil)
                }
                after(0.5) { dockState("window closed") }
            }
            after(7) {
                AppDelegate.showMainWindow()
                after(0.5) { dockState("window opened again") }
            }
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

    /// One line on stderr: the Dock icon, the menu bar icon and the main window.
    static func dockState(_ label: String) {
        let defaults = UserDefaults.standard
        let window = NSApp.windows.contains { AppDelegate.isMainWindow($0) && $0.isVisible }
        let dock = NSApp.activationPolicy() == .regular
        let icon = StatusItemController.shared?.isIconShown == true
        let line = "DOCK \(label): dock icon \(dock ? "yes" : "no"), menu bar icon \(icon ? "yes" : "no"), "
            + "window \(window ? "open" : "closed"), hideFromDock \(defaults.object(forKey: AppPreferences.hideFromDockKey) ?? "unset"), "
            + "showMenuBarIcon \(defaults.object(forKey: AppPreferences.showMenuBarIconKey) ?? "unset")"
            + (dock || icon ? "" : "  << NO WAY BACK IN")
        FileHandle.standardError.write(Data((line + "\n").utf8))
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
///     30–40  idle again
///     40–50  the menu bar panel is opened and closed every 0.3 s
///     50–60  idle again
///     60–70  the main window is in front, its stars twinkling
///     70–80  the same with "Twinkling stars" off
///     80–90  idle again, the window closed
///
/// With `HALCYON_DEBUG_PERF_PHASE` set to one phase (`idle`, `hud-shown`, `hud-toggling`,
/// `idle-after-hud`, `panel-toggling`, `idle-after-panel`, `window`, `window-still`) it plays
/// just that one, so the script can take a call graph of each phase in a launch of its own
/// (see `single(_:)`).
@MainActor
enum PerfScenario {
    private static var repeating: Timer?

    static func run() {
        // The main window costs something of its own: hidden until its own phase.
        DebugHooks.after(1) { hideWindow() }
        if let phase = ProcessInfo.processInfo.environment["HALCYON_DEBUG_PERF_PHASE"], !phase.isEmpty {
            single(phase)
            return
        }
        at(10) { HUDController.shared.show() }
        at(20) { repeatEvery(0.25) { HUDController.shared.toggle() } }
        at(30) { stopRepeating(); HUDController.shared.hide() }
        at(40) { repeatEvery(0.3) { DebugHooks.openPanel() } }
        at(50) { stopRepeating() }
        closePanelIfOpen(at: 50.3)
        at(60) { showWindow() }
        at(70) { UserDefaults.standard.set(false, forKey: StarfieldPreferences.twinkleKey) }
        at(80) { hideWindow() }
        // What should be on screen at the end of each phase, and what the app thinks is.
        for (seconds, phase) in [(2.0, "launched"), (9.5, "idle"), (19.5, "hud shown"), (31.0, "hud toggled"),
                                 (39.5, "idle after hud"), (52.0, "panel toggled"), (58.0, "idle after panel"),
                                 (69.5, "window"), (79.5, "window, stars still"), (88.0, "idle after window")] {
            at(seconds) { report(phase) }
        }
    }

    /// One phase on its own. The script samples 4–10 s into the launch, or 7–13 s for the
    /// "after" phases, by when the HUD's panels have been dropped and the panel's linger is over.
    private static func single(_ phase: String) {
        switch phase {
        case "hud-shown":
            at(2) { HUDController.shared.show() }
        case "hud-toggling":
            at(2) { repeatEvery(0.25) { HUDController.shared.toggle() } }
        case "idle-after-hud":
            at(1.5) { repeatEvery(0.25) { HUDController.shared.toggle() } }
            at(3.6) { stopRepeating(); HUDController.shared.hide() }
        case "panel-toggling":
            at(2) { repeatEvery(0.3) { DebugHooks.openPanel() } }
        case "idle-after-panel":
            at(1.5) { repeatEvery(0.3) { DebugHooks.openPanel() } }
            at(3.6) { stopRepeating() }
            closePanelIfOpen(at: 3.9)
        case "window":
            at(2) { showWindow() }
        case "window-still":
            UserDefaults.standard.set(false, forKey: StarfieldPreferences.twinkleKey)
            at(2) { showWindow() }
        case "hud-cycles":
            // Three times shown and hidden, far enough apart that the panels are dropped each
            // time: the script then checks that the dropped panels are gone, not piling up.
            for start in [1.0, 4.5, 8.0] {
                at(start) { HUDController.shared.show() }
                at(start + 1) { HUDController.shared.hide() }
            }
        default:
            break   // "idle"
        }
        for seconds in [3.9, 6.5, 13.0] { at(seconds) { report("\(phase) at \(seconds) s") } }
    }

    private static func at(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        DebugHooks.after(seconds, work)
    }

    /// The main window in front and key, as when it is opened from the menu bar.
    private static func showWindow() {
        // On the CI runner another app keeps the focus, so the window never becomes key and the
        // stars would never twinkle; measure them as if it had.
        StarfieldView.ignoresKeyWindow = true
        AppDelegate.showMainWindow()
        DebugHooks.after(0.3) { AppDelegate.updateActivationPolicy() }
    }

    private static func hideWindow() {
        for window in NSApp.windows where AppDelegate.isMainWindow(window) { window.orderOut(nil) }
        AppDelegate.updateActivationPolicy()
    }

    /// Clicks the menu bar icon again if the clicks left the panel open, and checks once more a
    /// second later (a click can land late when the main thread is busy).
    private static func closePanelIfOpen(at seconds: Double) {
        for delay in [0.0, 1.0] {
            at(seconds + delay) {
                DebugHooks.log("panel on screen: \(MenuBarPanel.isOnScreen)")
                if MenuBarPanel.isOnScreen { DebugHooks.openPanel() }
            }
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
        // Every window object still alive, shown or not: hidden ones that linger can still work.
        let alive = Dictionary(grouping: NSApp.windows, by: { "\(type(of: $0))" })
            .map { "\($0.value.count) \($0.key)" }.sorted().joined(separator: ", ")
        // Where the widget panels are, so the script can ask `leaks` what still holds one.
        let panels = NSApp.windows.filter { "\(type(of: $0))" == "WidgetPanel" }
            .map { "WidgetPanel at \(Unmanaged.passUnretained($0).toOpaque())" }
        DebugHooks.log("end of \(phase): window \(model.windowVisible), panel \(model.popoverVisible), "
                       + "hud \(model.hudVisible), ui \(model.uiVisible); HUD shown \(HUDController.shared.isVisible); "
                       + "panel open \(PanelPresence.isOpen); "
                       + "windows on screen: \(windows.isEmpty ? "none" : windows.joined(separator: "; ")); "
                       + "window objects: \(alive)"
                       + (panels.isEmpty ? "" : "; " + panels.joined(separator: ", ")))
    }

    /// Runs `action` every `interval` seconds until `stopRepeating()`.
    private static func repeatEvery(_ interval: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        stopRepeating()
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { action() }
        }
        RunLoop.main.add(timer, forMode: .common)
        repeating = timer
    }

    private static func stopRepeating() {
        repeating?.invalidate()
        repeating = nil
    }
}
