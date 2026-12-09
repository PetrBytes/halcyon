import AppKit
import Combine
import SwiftUI

/// The menu bar icon and the panel it opens, in plain AppKit.
///
/// SwiftUI's `MenuBarExtra(.window)` rebuilt and laid out its window each time it opened,
/// about 30 ms of main-thread work per click. Here the panel is made once and only ordered in
/// and out: opening it costs a window move, and its views stay as they were (they sample only
/// while it shows, see `PanelPresence`). The icon is a plain status bar button whose image and
/// title change only when the shown text does, so nothing in the menu bar redraws otherwise.
@MainActor
final class StatusItemController: NSObject {
    static private(set) var shared: StatusItemController?

    private let model: AppModel
    private var item: NSStatusItem?
    private var panel: MenuBarPanelWindow?
    private var cancellables: Set<AnyCancellable> = []
    private var defaultsObserver: NSObjectProtocol?
    private var resignObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var outsideClickMonitor: Any?
    private var lastTitle: String?
    private var lastSun: Bool?

    static func start(model: AppModel) {
        guard shared == nil else { return }
        let controller = StatusItemController(model: model)
        shared = controller
        controller.applyVisibility()
    }

    private init(model: AppModel) {
        self.model = model
        super.init()
        model.menuBar.objectWillChange
            .receive(on: RunLoop.main)   // after the change lands
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.updateButton() } }
            .store(in: &cancellables)
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        }
        trackKeepAwake()
        // Like a menu, the panel doesn't follow you to another Space.
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    // MARK: - The icon

    /// Whether the menu bar icon exists and macOS shows it (not removed by the user).
    var isIconShown: Bool { item?.isVisible == true }

    private var refreshPending = false

    /// Settings changes arrive while SwiftUI is still handling the click that made them (and
    /// adding a status item writes defaults of its own): apply them on the next turn of the
    /// run loop, once.
    private func scheduleRefresh() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshPending = false
                self.applyVisibility()
                self.updateButton()
            }
        }
    }

    private func applyVisibility() {
        let show = AppPreferences.showMenuBarIcon
        if show, item == nil {
            let made = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            made.autosaveName = "Halcyon"
            if let button = made.button {
                button.imagePosition = .imageLeading
                button.target = self
                button.action = #selector(toggle(_:))
                button.sendAction(on: [.leftMouseDown, .rightMouseDown])
                button.setAccessibilityTitle("Halcyon")
            }
            // Turning the setting on means "show it", even if macOS remembers it as removed.
            made.isVisible = true
            item = made
            lastTitle = nil
            lastSun = nil
            updateButton()
            AppDelegate.scheduleActivationPolicyUpdate()
        } else if !show, let made = item {
            close()
            NSStatusBar.system.removeStatusItem(made)
            item = nil
            // No icon in the menu bar: the Dock icon comes back right away.
            AppDelegate.scheduleActivationPolicyUpdate()
        }
    }

    private func updateButton() {
        guard let button = item?.button else { return }
        let defaults = UserDefaults.standard
        Format.fahrenheit = defaults.bool(forKey: Format.fahrenheitKey)
        let indicator = defaults.object(forKey: KeepAwake.Keys.menuBarIndicator) as? Bool ?? true
        let sun = indicator && KeepAwake.shared.isActive
        var parts = [model.menuBar.temperature.map(Format.degrees) ?? "--"]
        if defaults.bool(forKey: AppPreferences.menuBarShowsRPMKey), let rpm = model.menuBar.rpm {
            parts.append("\(rpm)")
        }
        let title = " " + parts.joined(separator: " ")
        if sun != lastSun {
            lastSun = sun
            if sun {
                let image = NSImage(systemSymbolName: "sun.max.fill", accessibilityDescription: "Keep Awake on")
                image?.isTemplate = true
                button.image = image
            } else {
                button.image = BrandGlyph.menuBar
            }
        }
        if title != lastTitle {
            lastTitle = title
            button.title = title
        }
    }

    /// KeepAwake is @Observable: watch `isActive` and re-arm after each change.
    private func trackKeepAwake() {
        withObservationTracking {
            _ = KeepAwake.shared.isActive
        } onChange: {
            Task { @MainActor [weak self] in
                self?.updateButton()
                self?.trackKeepAwake()
            }
        }
    }

    // MARK: - The panel

    var isOpen: Bool { panel?.isVisible == true }

    /// When the panel last closed. A click on the icon while the panel is open first takes key
    /// focus away from the panel, which closes it, and only then reaches `toggle`: that click
    /// means "close", so it mustn't open the panel again.
    private var closedAt: TimeInterval = 0

    @objc private func toggle(_ sender: Any?) {
        if isOpen {
            close()
        } else if ProcessInfo.processInfo.systemUptime - closedAt > 0.15 {
            open()
        }
    }

    func open() {
        guard let button = item?.button, let buttonWindow = button.window else { return }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let buttonFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = buttonWindow.screen ?? NSScreen.main
        panel.anchor(below: buttonFrame, on: screen)
        panel.makeKeyAndOrderFront(nil)
        button.highlight(true)
        // Close on a click anywhere else; watched only while the panel is open.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    func close() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
        item?.button?.highlight(false)
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        closedAt = ProcessInfo.processInfo.systemUptime
    }

    private func makePanel() -> MenuBarPanelWindow {
        let root = MenuBarPanel(model: model)
            .environmentObject(model)
            .themed(background: false)
            // No keyboard focus rings: the panel takes key to get Escape and text fields, and
            // then marks its first button (Settings) with a blue square that looks selected.
            .focusEffectDisabled()
            .background(PanelMaterial())
            .clipShape(RoundedRectangle(cornerRadius: MenuBarPanelWindow.cornerRadius, style: .continuous))
        let panel = MenuBarPanelWindow(content: NSHostingView(rootView: root))
        panel.onEscape = { [weak self] in self?.close() }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        return panel
    }
}

/// The borderless window the panel lives in. It can take key (text fields, Escape) without
/// making Halcyon the active app, and keeps its top edge under the icon when its content
/// grows or shrinks.
final class MenuBarPanelWindow: NSPanel {
    static let cornerRadius: CGFloat = 12
    var onEscape: (() -> Void)?
    private var top: CGFloat?
    private var screenFrame: CGRect = .zero

    init(content: NSView) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 344, height: 400),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        animationBehavior = .none
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace, .fullScreenAuxiliary]
        contentView = content
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { onEscape?() }

    /// Puts the panel's top-left under the icon, kept on screen.
    func anchor(below button: CGRect, on screen: NSScreen?) {
        screenFrame = screen?.visibleFrame ?? .zero
        anchorX = button.minX
        top = button.minY - 4
        place(size: frame.size)
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        guard top != nil else { return super.setFrame(frameRect, display: flag) }
        super.setFrame(placed(size: frameRect.size), display: flag)
        invalidateShadow()
    }

    private func place(size: CGSize) {
        super.setFrame(placed(size: size), display: false)
    }

    private func placed(size: CGSize) -> NSRect {
        guard let top else { return NSRect(origin: frame.origin, size: size) }
        var x = anchorX ?? frame.minX
        if !screenFrame.isEmpty {
            x = min(max(x, screenFrame.minX + 6), screenFrame.maxX - size.width - 6)
        }
        return NSRect(x: x, y: top - size.height, width: size.width, height: size.height)
    }

    private var anchorX: CGFloat?
}

/// The system's menu material behind the panel, as a menu bar panel has.
struct PanelMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
