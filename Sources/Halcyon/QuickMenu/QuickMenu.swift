import AppKit
import Carbon.HIToolbox
import HUDKit
import Observation
import SwiftUI

/// The quick menu: a small panel of switches, pinned Shortcuts and an Ask box. It opens when
/// the pointer rests in a screen corner (the hot corner) or with a shortcut, and closes when
/// the pointer leaves it, on Esc, or on a click elsewhere.
///
/// The widget HUD is click-through and fades away from the pointer; this panel is the
/// opposite: made to be pointed at and typed into.
@MainActor @Observable
final class QuickMenu {
    static let shared = QuickMenu()

    /// What the Ask box is doing.
    enum AskState: Equatable {
        case idle
        case running
        case answer(String)
        case failed(String)
    }

    var askText = ""
    private(set) var askState: AskState = .idle
    /// The quick menu's own shortcut.
    let hotKey: GlobalHotKey

    @ObservationIgnored private var panel: FloatingPanel?
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var leaveTimer: Timer?
    @ObservationIgnored private var outsideSince: Date?
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var askTask: Task<Void, Never>?

    private init() {
        hotKey = GlobalHotKey(id: 4)   // 1 HUD, 2 Keep Awake, 3 clipboard
    }

    // MARK: Settings

    enum Keys {
        /// Bool, default off: the hot corner opens the quick menu.
        static let cornerEnabled = "quickMenu.cornerEnabled"
        /// String, a ScreenCorner raw value. Default bottom left.
        static let corner = "quickMenu.corner"
        /// Int, milliseconds the pointer must rest in the corner. Default 250.
        static let delay = "quickMenu.delayMs"
        /// Bool, default off: the shortcut opens the quick menu.
        static let shortcutEnabled = "quickMenu.shortcutEnabled"
        /// Data, a JSON KeyCombo. Default ⌃⌥Space.
        static let shortcut = "quickMenu.shortcut"
        /// String, an AskEngine raw value. Default Claude.
        static let engine = "quickMenu.askEngine"
        /// String, the Shortcut the Ask box runs when the engine is "Shortcut".
        static let askShortcut = "quickMenu.askShortcut"
        /// String, extra arguments for Claude Code (advanced).
        static let claudeCodeArguments = "quickMenu.claudeCodeArguments"
        /// String, pinned Shortcuts' names, one per line.
        static let pinnedShortcuts = "quickMenu.pinnedShortcuts"
    }

    static let delays = [0, 150, 250, 500, 1000]

    static let defaultShortcut = KeyCombo(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(controlKey | optionKey),
                                          display: "⌃⌥Space")

    static var cornerEnabled: Bool { UserDefaults.standard.object(forKey: Keys.cornerEnabled) as? Bool ?? false }
    static var corner: ScreenCorner {
        ScreenCorner(rawValue: UserDefaults.standard.string(forKey: Keys.corner) ?? "") ?? .bottomLeft
    }
    static var delayMs: Int { UserDefaults.standard.object(forKey: Keys.delay) as? Int ?? 250 }
    static var shortcutEnabled: Bool { UserDefaults.standard.object(forKey: Keys.shortcutEnabled) as? Bool ?? false }
    static var shortcut: KeyCombo { decode(UserDefaults.standard.data(forKey: Keys.shortcut)) }
    static var engine: AskEngine {
        AskEngine(rawValue: UserDefaults.standard.string(forKey: Keys.engine) ?? "") ?? .claude
    }
    static var askShortcut: String { UserDefaults.standard.string(forKey: Keys.askShortcut) ?? "" }
    static var claudeCodeArguments: String { UserDefaults.standard.string(forKey: Keys.claudeCodeArguments) ?? "" }
    static var pinnedShortcuts: [String] {
        (UserDefaults.standard.string(forKey: Keys.pinnedShortcuts) ?? "")
            .split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    static func decode(_ data: Data?) -> KeyCombo {
        guard let data, !data.isEmpty, let combo = try? JSONDecoder().decode(KeyCombo.self, from: data)
        else { return defaultShortcut }
        return combo
    }

    static func encode(_ combo: KeyCombo) -> Data { (try? JSONEncoder().encode(combo)) ?? Data() }

    // MARK: Control

    /// Once at launch.
    func setUp(model: AppModel) {
        self.model = model
        hotKey.onPress = { QuickMenu.shared.toggle() }
        applySettings()
    }

    func applySettings() {
        hotKey.register(Self.shortcutEnabled ? Self.shortcut : nil)
        HotCorner.shared.update(enabled: Self.cornerEnabled, corner: Self.corner, delayMs: Self.delayMs)
    }

    var isOpen: Bool { panel?.isVisible == true }

    func toggle() {
        if isOpen { close() } else { open(at: nil) }
    }

    /// Opens in `corner` of the screen under the pointer, or next to the pointer.
    func open(at corner: ScreenCorner?) {
        guard let panel = self.panel ?? makePanel() else { return }
        self.panel = panel
        panel.fitToContent()
        let pointer = NSEvent.mouseLocation
        if let corner, let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main {
            panel.place(in: corner, of: screen)
        } else {
            panel.place(near: pointer)
        }
        panel.present()
        installMonitors(closeWhenPointerLeaves: corner != nil)
    }

    func close() {
        removeMonitors()
        panel?.orderOut(nil)
        HotCorner.shared.menuClosed()
    }

    /// Runs `action`, then closes the menu (for buttons that open a window elsewhere).
    func perform(closing: Bool = true, _ action: () -> Void) {
        if closing { close() }
        action()
    }

    private func makePanel() -> FloatingPanel? {
        guard let model else { return nil }
        let panel = FloatingPanel(rootView: AnyView(QuickMenuView(menu: self, model: model).themed(background: false)),
                                  cornerRadius: 16)
        panel.onResignKey = { [weak self] in
            // Closing while a question runs would hide the answer; keep it until it's seen.
            guard let self, self.askState != .running else { return }
            self.close()
        }
        return panel
    }

    /// Re-measures the panel after its content changed size (an answer arrived).
    func contentChanged() {
        guard let panel, panel.isVisible else { return }
        let top = panel.frame.maxY, left = panel.frame.minX
        panel.fitToContent()
        let size = panel.frame.size
        var origin = CGPoint(x: left, y: top - size.height)
        if let visible = panel.screen?.visibleFrame {
            origin.y = max(visible.minY + 4, min(origin.y, visible.maxY - size.height - 4))
        }
        panel.setFrameOrigin(origin)
    }

    // MARK: Closing on its own

    private func installMonitors(closeWhenPointerLeaves: Bool) {
        removeMonitors()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                guard event.keyCode == UInt16(kVK_Escape), QuickMenu.shared.isOpen else { return event }
                QuickMenu.shared.close()
                return nil
            }
        }
        guard closeWhenPointerLeaves else { return }
        outsideSince = nil
        let timer = Timer(timeInterval: 0.15, repeats: true) { _ in
            MainActor.assumeIsolated { QuickMenu.shared.checkPointer() }
        }
        RunLoop.main.add(timer, forMode: .common)
        leaveTimer = timer
    }

    private func removeMonitors() {
        leaveTimer?.invalidate()
        leaveTimer = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// Closes once the pointer has been away from the menu for a moment, unless the person
    /// is typing or waiting for an answer.
    private func checkPointer() {
        guard let panel, panel.isVisible else { return }
        let inside = panel.frame.insetBy(dx: -28, dy: -28).contains(NSEvent.mouseLocation)
        let busy = !askText.isEmpty || askState != .idle
        if inside || busy {
            outsideSince = nil
        } else if let since = outsideSince {
            if Date().timeIntervalSince(since) > 0.45 { close() }
        } else {
            outsideSince = Date()
        }
    }

    // MARK: Ask

    func ask() {
        let text = askText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, askState != .running else { return }
        let engine = Self.engine
        if engine.opensInBrowser {
            engine.open(text)
            askText = ""
            close()
            return
        }
        askState = .running
        contentChanged()
        askTask = Task { @MainActor in
            let result = await engine.run(text)
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let answer):
                askState = .answer(answer.isEmpty ? "Done." : answer)
                askText = ""
            case .failure(let error):
                askState = .failed(error.message)
            }
            contentChanged()
        }
    }

    func cancelAsk() {
        askTask?.cancel()
        askTask = nil
        askState = .idle
        contentChanged()
    }

    func dismissAnswer() {
        askState = .idle
        contentChanged()
    }
}

/// Watches for the pointer resting in the chosen screen corner.
///
/// Uses a global mouse-moved monitor, which needs no permission and costs nothing while the
/// pointer is still. Off unless turned on in Settings › Quick Menu.
@MainActor
final class HotCorner {
    static let shared = HotCorner()

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var corner: ScreenCorner = .bottomLeft
    private var delay: TimeInterval = 0.25
    private var pending: DispatchWorkItem?
    /// After the menu closes, the pointer must leave the corner before it can open it again.
    private var armed = true

    func update(enabled: Bool, corner: ScreenCorner, delayMs: Int) {
        self.corner = corner
        delay = Double(max(0, delayMs)) / 1000
        if enabled {
            guard globalMonitor == nil else { return }
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { _ in
                MainActor.assumeIsolated { HotCorner.shared.pointerMoved() }
            }
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { event in
                MainActor.assumeIsolated { HotCorner.shared.pointerMoved() }
                return event
            }
        } else {
            if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
            if let localMonitor { NSEvent.removeMonitor(localMonitor) }
            globalMonitor = nil
            localMonitor = nil
            pending?.cancel()
        }
    }

    func menuClosed() {
        armed = !isInCorner(NSEvent.mouseLocation)
    }

    private func isInCorner(_ point: CGPoint) -> Bool {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return false }
        return ScreenCorner.corner(of: point, in: screen.frame) == corner
    }

    private func pointerMoved() {
        let point = NSEvent.mouseLocation
        guard isInCorner(point) else {
            armed = true
            pending?.cancel()
            pending = nil
            return
        }
        // Dragging into a corner (a window, a file) shouldn't open anything.
        guard armed, pending == nil, NSEvent.pressedMouseButtons == 0, !QuickMenu.shared.isOpen else { return }
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                let shared = HotCorner.shared
                shared.pending = nil
                guard shared.isInCorner(NSEvent.mouseLocation), NSEvent.pressedMouseButtons == 0 else { return }
                shared.armed = false
                QuickMenu.shared.open(at: shared.corner)
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}
