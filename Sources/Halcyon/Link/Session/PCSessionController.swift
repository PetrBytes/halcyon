import AppKit
import HalcyonLink
import HUDKit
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
        // Its own look in Command-Tab and the Dock while it's open, so the session is easy to
        // find among other apps.
        NSApp.applicationIconImage = Self.sessionIcon()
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
        NSApp.applicationIconImage = nil  // back to the app's own icon
        DispatchQueue.main.async { AppDelegate.updateActivationPolicy() }
    }

    /// The app icon with a display badge in the corner, drawn once.
    private static var cachedIcon: NSImage?
    private static func sessionIcon() -> NSImage {
        if let cachedIcon { return cachedIcon }
        // The bundle's own icon (applicationIconImage may already be this one).
        let base = NSImage(named: NSImage.applicationIconName) ?? NSApp.applicationIconImage ?? NSImage()
        let side: CGFloat = 512
        let icon = NSImage(size: NSSize(width: side, height: side))
        icon.lockFocus()
        base.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        let d = side * 0.46
        let badge = NSRect(x: side - d - side * 0.02, y: side * 0.02, width: d, height: d)
        let ring = NSBezierPath(ovalIn: badge)
        Palette.nsP3(0.027, 0.039, 0.078).setFill()   // Palette.night
        ring.fill()
        let inner = NSBezierPath(ovalIn: badge.insetBy(dx: d * 0.07, dy: d * 0.07))
        Palette.nsP3(0.090, 0.560, 0.960).setFill()   // Palette.wing
        inner.fill()
        let config = NSImage.SymbolConfiguration(pointSize: d * 0.42, weight: .semibold)
            .applying(.init(paletteColors: [.white]))
        if let glyph = NSImage(systemSymbolName: "desktopcomputer", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) {
            let g = glyph.size
            glyph.draw(in: NSRect(x: badge.midX - g.width / 2, y: badge.midY - g.height / 2,
                                  width: g.width, height: g.height))
        }
        icon.unlockFocus()
        cachedIcon = icon
        return icon
    }

    func windowDidEnterFullScreen(_ notification: Notification) { PCSessionStore.shared.isFullScreen = true }
    func windowDidExitFullScreen(_ notification: Notification) { PCSessionStore.shared.isFullScreen = false }
}
