import AppKit
import HalcyonLink
import SwiftUI

/// "Join session": the paired PC's live dashboard in a window of its own, full screen by
/// default, like joining a remote desktop session. Esc closes the customise panel, then
/// leaves. Nothing streams once it is closed: the view's demand ends with it.
@MainActor
final class PCSessionController: NSObject, NSWindowDelegate {
    static let shared = PCSessionController()
    static let windowID = "pc-session"

    private var window: NSWindow?
    private var keyMonitor: Any?

    var isOpen: Bool { window != nil }

    func join() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = visible.insetBy(dx: min(80, visible.width * 0.06), dy: min(50, visible.height * 0.05))
        let w = NSWindow(contentRect: frame,
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "PC Session"
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.fullScreenPrimary, .managed]
        w.backgroundColor = NSColor(red: 0.02, green: 0.04, blue: 0.09, alpha: 1)
        w.appearance = NSAppearance(named: .darkAqua)
        w.minSize = NSSize(width: 860, height: 560)
        w.identifier = NSUserInterfaceItemIdentifier(Self.windowID)
        w.delegate = self
        w.contentView = NSHostingView(rootView: PCSessionView(
            onLeave: { PCSessionController.shared.leave() },
            onToggleFullScreen: { PCSessionController.shared.toggleFullScreen() }))
        window = w
        // A menu-bar-only (accessory) app can't take a full-screen Space: become a regular
        // app first, while the session is open.
        AppDelegate.updateActivationPolicy()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        PCSessionStore.shared.page = .overview
        PCSessionStore.shared.trail = []
        if PCSessionStore.shared.settings.fullScreen {
            enterFullScreen(w, attempt: 0)
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                PCSessionController.shared.handleKey(event) ? nil : event
            }
        }
    }

    func leave() {
        window?.close()
    }

    func toggleFullScreen() {
        guard let window else { return }
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        } else {
            enterFullScreen(window, attempt: 0)
        }
    }

    /// Full screen needs the app active and regular, and the window on screen; right after a
    /// policy change macOS can ignore the request, so it is asked again once if it didn't take.
    private func enterFullScreen(_ w: NSWindow, attempt: Int) {
        AppDelegate.updateActivationPolicy()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 0.15 : 0.4)) { [weak self] in
            guard let self, self.window === w, !w.styleMask.contains(.fullScreen) else { return }
            w.toggleFullScreen(nil)
            guard attempt == 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self, self.window === w, !w.styleMask.contains(.fullScreen),
                      !PCSessionStore.shared.isFullScreen else { return }
                self.enterFullScreen(w, attempt: 1)
            }
        }
    }

    var isFullScreen: Bool { window?.styleMask.contains(.fullScreen) == true }

    /// Esc: first closes the customise panel, then goes back a page, then leaves the session.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, event.keyCode == 53,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        let store = PCSessionStore.shared
        if store.customizing {
            store.customizing = false
        } else if store.back() {
            // Went back a page.
        } else {
            leave()
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        PCSessionStore.shared.customizing = false
        // Tear the views down now, so their demand on the link ends with the window.
        window?.contentView = nil
        window = nil
        PCSessionStore.shared.isFullScreen = false
        DispatchQueue.main.async { AppDelegate.updateActivationPolicy() }
    }

    func windowDidEnterFullScreen(_ notification: Notification) { PCSessionStore.shared.isFullScreen = true }
    func windowDidExitFullScreen(_ notification: Notification) { PCSessionStore.shared.isFullScreen = false }
}
