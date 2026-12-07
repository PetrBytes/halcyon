import AppKit
import Observation
import SwiftUI

/// Shows, hides and arranges the floating widget HUD.
///
/// Each widget gets its own small borderless panel above other windows (one full-screen window
/// would cost a screen-sized backing store). Panels ignore the mouse, so clicks reach the apps
/// underneath, and fade as the pointer approaches. Arranging (edit mode) is started from the
/// app window only; then the panels take the mouse and can be dragged, snapping to the screen
/// edges and to each other.
///
/// Cost when hidden: no panels, no views, no event monitors; only the Carbon shortcut stays
/// registered. The panels and their views live on for `keepAlive` seconds after the HUD hides,
/// so pressing the shortcut again and again shows the same panels at once instead of building
/// every window and view again and restarting the monitors behind them each time.
@MainActor @Observable
public final class HUDController {
    public static let shared = HUDController()

    /// Seconds the hidden panels are kept before they are dropped and sampling stops.
    public static let keepAlive: TimeInterval = 2
    /// A show or hide this soon after the previous one skips the fade. With the shortcut
    /// pressed over and over, fades back to back kept the window server blending every widget's
    /// blur at the display's refresh rate.
    static let quickToggle: TimeInterval = 0.6

    public private(set) var isVisible = false
    public private(set) var isEditing = false

    /// Wraps every widget view, e.g. to hand it the app's environment objects.
    @ObservationIgnored public var decorate: @MainActor (AnyView) -> AnyView = { $0 }
    /// Told true when the HUD is shown with fresh panels, false when they are dropped (`keepAlive`
    /// seconds after it hides, unless it is shown again first). In between, the widgets'
    /// data stays current, ready for the next show.
    @ObservationIgnored public var onVisibilityChange: (@MainActor (Bool) -> Void)?
    /// Opens the app's Widgets settings, scrolled to a widget when an id is given.
    @ObservationIgnored public var openSettings: (@MainActor (String?) -> Void)?

    private var store: HUDStore { .shared }
    private var registry: WidgetRegistry { .shared }
    @ObservationIgnored private var panels: [String: WidgetPanel] = [:]
    @ObservationIgnored private var toolbar: NSPanel?
    @ObservationIgnored private var mouseMonitors: [Any] = []
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var lastFadeUpdate: TimeInterval = 0
    @ObservationIgnored private var trailingFadePending = false
    @ObservationIgnored private var screen: NSScreen?
    @ObservationIgnored private var wasVisibleBeforeEditing = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var hideGeneration = 0
    @ObservationIgnored private var dragging: WidgetPanel?
    /// Panels and views exist (shown, or hidden and kept for `keepAlive`).
    @ObservationIgnored private var live = false
    @ObservationIgnored private var dropPanels: DispatchWorkItem?
    @ObservationIgnored private var lastShowOrHide: TimeInterval = -.infinity

    public init() {}

    /// Call once at launch, after registering widgets.
    public func start() {
        guard !started else { return }
        started = true
        GlobalHotKey.shared.onPress = { [weak self] in self?.hotKeyPressed() }
        GlobalHotKey.shared.onRelease = { [weak self] in self?.hotKeyReleased() }
        let center = NotificationCenter.default
        _ = center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
        // Changes are saved a moment after they happen; don't lose the last one on quit.
        _ = center.addObserver(forName: NSApplication.willTerminateNotification,
                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { HUDStore.shared.saveNow() }
        }
        applySettings()
        if store.settings.isEnabled && store.settings.showAtLaunch { show() }
    }

    // MARK: - Showing and hiding

    public func toggle() {
        isVisible ? hide() : show()
    }

    public func show() {
        guard !isVisible, store.settings.isEnabled || isEditing else { return }
        isVisible = true
        hideGeneration += 1
        dropPanels?.cancel()
        dropPanels = nil
        // Kept panels only need what changed (settings, or the display with the pointer).
        screen = targetScreen()
        syncPanels()
        let quick = isQuickToggle()
        for panel in panels.values {
            if !panel.isVisible { panel.alphaValue = 0 }
            panel.orderFrontRegardless()
        }
        updateFade(duration: quick ? 0.01 : 0.18)
        updateMouseTracking()
        if !live {
            live = true
            onVisibilityChange?(true)
        }
    }

    public func hide() {
        guard isVisible, !isEditing else { return }
        isVisible = false
        updateMouseTracking()
        let generation = hideGeneration
        let quick = isQuickToggle()
        NSAnimationContext.runAnimationGroup({ context in
            // Not 0: a new animation replaces a fade still running, where setting the value wouldn't.
            context.duration = quick ? 0.01 : 0.14
            for panel in panels.values {
                // Recorded so a show() during this fade-out animates the panel back in.
                panel.targetAlpha = 0
                panel.animator().alphaValue = 0
            }
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isVisible, self.hideGeneration == generation else { return }
                for panel in self.panels.values { panel.orderOut(nil) }
            }
        })
        let drop = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isVisible, self.hideGeneration == generation else { return }
                self.dropAllPanels()
            }
        }
        dropPanels?.cancel()
        dropPanels = drop
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.keepAlive, execute: drop)
    }

    /// True when the previous show or hide was less than `quickToggle` ago.
    private func isQuickToggle() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        defer { lastShowOrHide = now }
        return now - lastShowOrHide < Self.quickToggle
    }

    /// Drops the hidden panels and their views, which stops everything they were sampling.
    private func dropAllPanels() {
        dropPanels?.cancel()
        dropPanels = nil
        removeAllPanels()
        guard live else { return }
        live = false
        onVisibilityChange?(false)
    }

    private func hotKeyPressed() {
        guard !isEditing else { return }
        switch store.settings.activation {
        case .toggle: toggle()
        case .hold: show()
        }
    }

    private func hotKeyReleased() {
        guard !isEditing, store.settings.activation == .hold else { return }
        hide()
    }

    // MARK: - Edit mode (from the app window only)

    /// Shows every enabled widget and lets the user drag them. Esc or Done ends it.
    public func beginEditing() {
        guard !isEditing else { return }
        wasVisibleBeforeEditing = isVisible
        isEditing = true
        if !isVisible { show() } else { syncPanels() }
        for panel in panels.values {
            panel.setEditing(true)
            panel.orderFrontRegardless()
        }
        updateFade(duration: 0.15)
        updateMouseTracking()
        showToolbar()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }   // Esc
            MainActor.assumeIsolated { self?.endEditing() }
            return nil
        }
    }

    public func endEditing() {
        guard isEditing else { return }
        isEditing = false
        dragging = nil
        for panel in panels.values { panel.setEditing(false) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        toolbar?.orderOut(nil)
        toolbar = nil
        store.saveNow()
        if wasVisibleBeforeEditing {
            updateFade(duration: 0.15)
            updateMouseTracking()
        } else {
            hide()
        }
    }

    public func resetLayout() {
        store.resetLayout()
        layoutPanels(animate: true)
    }

    // MARK: - Settings

    private func applySettings() {
        withObservationTracking {
            let settings = store.settings
            GlobalHotKey.shared.register(settings.isEnabled ? settings.hotKey : nil)
            _ = store.widgets
        } onChange: {
            Task { @MainActor in HUDController.shared.settingsChanged() }
        }
    }

    private func settingsChanged() {
        applySettings()
        if !store.settings.isEnabled && !isEditing {
            hide()
            if !isVisible { dropAllPanels() }   // switched off: nothing to keep
            return
        }
        guard isVisible else { return }   // kept panels catch up in show()
        syncPanels()
        for panel in panels.values where !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        updateFade(duration: 0.15)
        updateMouseTracking()
    }

    // MARK: - Panels

    /// A display was connected, removed or rearranged: stay on the same display while it is
    /// there, otherwise move to the one the settings pick.
    private func screensChanged() {
        if let id = screen?.hudDisplayID {
            screen = NSScreen.screens.first { $0.hudDisplayID == id } ?? targetScreen()
        }
        layoutPanels(animate: false)
        if isEditing { showToolbar() }
    }

    private func targetScreen() -> NSScreen? {
        if store.settings.display == .withCursor {
            let mouse = NSEvent.mouseLocation
            if let s = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) { return s }
        }
        return NSScreen.screens.first ?? NSScreen.main
    }

    /// Creates panels for newly enabled widgets, removes disabled ones, applies settings.
    private func syncPanels() {
        let enabled = registry.kinds.filter { store.isEnabled($0.id) }
        let ids = Set(enabled.map(\.id))
        for (id, panel) in panels where !ids.contains(id) {
            panel.tearDown()
            panels[id] = nil
        }
        let settings = store.settings
        for kind in enabled {
            let panel = panels[kind.id] ?? makePanel(kind)
            panels[kind.id] = panel
            panel.apply(settings)
            panel.setEditing(isEditing)
        }
        layoutPanels(animate: false)
    }

    private func makePanel(_ kind: WidgetKind) -> WidgetPanel {
        let context = store.makeContext(for: kind, placement: .hud)
        let id = kind.id
        // The content takes its full height and reports it, so the panel grows and shrinks with
        // it (rows arriving after the first sample, say). Measuring the hosting view's ideal
        // size alone missed such changes.
        let content = kind.makeContent(context)
            .frame(width: kind.info.width)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.hudChrome, .panel)
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { [weak self] size in
                MainActor.assumeIsolated { self?.contentResized(id, to: size) }
            }
        let panel = WidgetPanel(widgetID: kind.id, rootView: decorate(AnyView(content)))
        panel.alphaValue = 0
        panel.onResize = { [weak self] in self?.layoutPanels(animate: false) }
        panel.onDrag = { [weak self] panel, origin in self?.drag(panel, to: origin) }
        panel.onDragEnd = { [weak self] panel in self?.dragEnded(panel) }
        return panel
    }

    private func removeAllPanels() {
        for panel in panels.values { panel.tearDown() }
        panels.removeAll()
    }

    private func area(of screen: NSScreen) -> CGRect {
        screen.visibleFrame.insetBy(dx: HUDGeometry.margin, dy: HUDGeometry.margin)
    }

    private func contentResized(_ id: String, to size: CGSize) {
        guard let panel = panels[id], panel.reportedSize != size else { return }
        panel.reportedSize = size
        layoutPanels(animate: false)
    }

    /// Widgets the user placed keep their spot. The others start at their default spot and
    /// slide away from their screen edge until they clear the widgets already laid out, so
    /// default spots never overlap, whatever the screen and widget sizes.
    private func layoutPanels(animate: Bool) {
        guard let screen = screen ?? targetScreen() else { return }
        let free = area(of: screen)
        let ordered = registry.kinds.compactMap { panels[$0.id] }
        var placed: [CGRect] = []
        for panel in ordered where store.position(for: panel.widgetID) != nil {
            placed.append(place(panel, in: free, avoiding: nil, animate: animate))
        }
        for panel in ordered where store.position(for: panel.widgetID) == nil {
            placed.append(place(panel, in: free, avoiding: placed, animate: animate))
        }
    }

    /// Moves a panel to where it belongs and returns that frame. The one being dragged stays put.
    private func place(_ panel: WidgetPanel, in free: CGRect, avoiding others: [CGRect]?,
                       animate: Bool) -> CGRect {
        guard panel !== dragging else { return panel.frame }
        let info = registry.kind(panel.widgetID)?.info
        let position = store.position(for: panel.widgetID) ?? info?.defaultPosition ?? .topCenter
        var frame = HUDGeometry.frame(for: position, size: panel.fittingContentSize(), in: free)
        if let others {
            frame = HUDGeometry.clear(frame, of: others, in: free, downward: position.y <= 0.5)
        }
        if frame != panel.frame {
            panel.setFrame(frame, display: true, animate: animate)
            panel.invalidateShadow()
        }
        return frame
    }

    private func drag(_ panel: WidgetPanel, to origin: CGPoint) {
        guard let screen = screen ?? panel.screen else { return }
        dragging = panel
        let proposed = CGRect(origin: origin, size: panel.frame.size)
        let others = panels.values.filter { $0 !== panel }.map(\.frame)
        // Kept inside the margins: a saved position can't express a spot in them, so a widget
        // dropped there would jump when the HUD next lays it out.
        let free = area(of: screen)
        let snapped = HUDGeometry.snap(proposed, area: free, bounds: free, others: others)
        panel.setFrameOrigin(snapped.origin)
    }

    private func dragEnded(_ panel: WidgetPanel) {
        dragging = nil
        guard let screen = screen ?? panel.screen else { return }
        store.setPosition(HUDGeometry.position(for: panel.frame, in: area(of: screen)), for: panel.widgetID)
    }

    // MARK: - Proximity fade

    private func updateMouseTracking() {
        let wanted = isVisible && !isEditing && store.settings.fadeNearCursor
        if wanted, mouseMonitors.isEmpty {
            let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
            // Mouse-move monitors need no permission (only key monitors do).
            if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
                MainActor.assumeIsolated { self?.pointerMoved() }
            }) { mouseMonitors.append(global) }
            if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
                MainActor.assumeIsolated { self?.pointerMoved() }
                return event
            }) { mouseMonitors.append(local) }
        } else if !wanted, !mouseMonitors.isEmpty {
            for monitor in mouseMonitors { NSEvent.removeMonitor(monitor) }
            mouseMonitors.removeAll()
        }
    }

    /// At most ~30 updates a second, plus one trailing update so the final position counts.
    private func pointerMoved() {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastFadeUpdate >= 1.0 / 30 {
            lastFadeUpdate = now
            updateFade(duration: 0.12)
        } else if !trailingFadePending {
            trailingFadePending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 30) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.trailingFadePending = false
                    self.lastFadeUpdate = ProcessInfo.processInfo.systemUptime
                    self.updateFade(duration: 0.12)
                }
            }
        }
    }

    private func updateFade(duration: TimeInterval) {
        guard isVisible else { return }
        let settings = store.settings
        let base = CGFloat(min(max(settings.opacity, 0.3), 1))
        let pointer = NSEvent.mouseLocation
        // Widgets never cover the menu bar or the Dock, so a pointer there (using a menu, say)
        // isn't reaching for anything under them: no fade.
        let pointerOverWindows = NSScreen.screens.contains { NSMouseInRect(pointer, $0.visibleFrame, false) }
        var changes: [(WidgetPanel, CGFloat)] = []
        for panel in panels.values {
            var target = base
            if isEditing {
                target = 1
            } else if settings.fadeNearCursor, pointerOverWindows {
                let d = HUDGeometry.distance(from: pointer, to: panel.frame)
                let f = HUDGeometry.fadeFactor(distance: d, near: 2, far: CGFloat(settings.fadeDistance), floor: 0.05)
                // 0.05 steps: no window server work for sub-visible changes.
                target = f >= 0.999 ? base : max(0.04, ((base * f) * 20).rounded() / 20)
            }
            if abs(panel.targetAlpha - target) > 0.001 {
                panel.targetAlpha = target
                changes.append((panel, target))
            }
        }
        guard !changes.isEmpty else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            for (panel, alpha) in changes { panel.animator().alphaValue = alpha }
        }
    }

    // MARK: - Edit toolbar

    private func showToolbar() {
        guard let screen = screen ?? targetScreen() else { return }
        let bar = EditToolbar(onReset: { [weak self] in self?.resetLayout() },
                              onDone: { [weak self] in self?.endEditing() })
        let panel = toolbar ?? makeToolbarPanel(AnyView(bar))
        let size = panel.contentView?.fittingSize ?? CGSize(width: 460, height: 52)
        let visible = screen.visibleFrame
        panel.setFrame(CGRect(x: (visible.midX - size.width / 2).rounded(), y: visible.maxY - size.height - 8,
                              width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        toolbar = panel
    }

    private func makeToolbarPanel(_ root: AnyView) -> NSPanel {
        let panel = ToolbarPanel(contentRect: CGRect(x: 0, y: 0, width: 460, height: 52),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = NSImage.roundedMask(radius: 14)
        let host = NSHostingView(rootView: root)
        host.autoresizingMask = [.width, .height]
        effect.addSubview(host)
        panel.contentView = effect
        let size = host.fittingSize
        panel.setContentSize(size)
        host.frame = effect.bounds
        return panel
    }
}

/// The bar at the top of the screen while arranging widgets.
private struct EditToolbar: View {
    let onReset: () -> Void
    let onDone: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "hand.draw")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Arranging widgets").font(.system(size: 13, weight: .semibold))
                Text("Drag to move. They snap to the edges and to each other.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Reset", action: onReset)
            Button("Done", action: onDone)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
        }
        .controlSize(.regular)
        .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 9)
        .frame(width: 470)
        .environment(\.colorScheme, .dark)
    }
}

private final class ToolbarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// A widget's window: glass background, the SwiftUI view, and a drag surface in edit mode.
final class WidgetPanel: NSPanel {
    let widgetID: String
    var targetAlpha: CGFloat = -1
    var onResize: (() -> Void)?
    var onDrag: ((WidgetPanel, CGPoint) -> Void)?
    var onDragEnd: ((WidgetPanel) -> Void)?

    private let effect = NSVisualEffectView()
    private let host: SizingHostingView
    private var dragView: DragSurface?

    init(widgetID: String, rootView: AnyView) {
        self.widgetID = widgetID
        host = SizingHostingView(rootView: rootView)
        super.init(contentRect: CGRect(x: 0, y: 0, width: 260, height: 120),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        animationBehavior = .none
        isMovable = false

        effect.blendingMode = .behindWindow
        effect.state = .active   // stay frosted although Halcyon is almost never the active app
        effect.material = .hudWindow
        effect.maskImage = NSImage.roundedMask(radius: HUDMetrics.cornerRadius)
        contentView = effect

        host.sizingOptions = [.intrinsicContentSize]
        host.autoresizingMask = [.width, .height]
        host.frame = effect.bounds
        effect.addSubview(host)
        host.onResize = { [weak self] in self?.onResize?() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Ends the widget's view tree now, so its `.task`s, and the monitors they hold, stop.
    ///
    /// Taking the panel out of `panels` isn't enough: AppKit can keep a window that has been on
    /// screen alive for a long while after, and its SwiftUI views kept sampling and redrawing
    /// every second with nothing on screen.
    func tearDown() {
        orderOut(nil)
        host.onResize = nil
        host.rootView = AnyView(EmptyView())
        host.removeFromSuperview()
        onResize = nil
        onDrag = nil
        onDragEnd = nil
        close()
    }

    /// The content's size as it last measured itself; follows rows coming and going.
    var reportedSize: CGSize?

    func fittingContentSize() -> CGSize {
        let size = reportedSize ?? host.fittingSize
        return CGSize(width: max(40, size.width.rounded(.up)), height: max(30, size.height.rounded(.up)))
    }

    /// Runs on every show: sets only what differs, since setting a window's appearance, even
    /// to the same one, makes every view in it draw again.
    func apply(_ settings: HUDSettings) {
        let name: NSAppearance.Name?
        let material: NSVisualEffectView.Material
        switch settings.appearance {
        case .dark: (name, material) = (.darkAqua, .hudWindow)
        case .light: (name, material) = (.aqua, .popover)
        case .system: (name, material) = (nil, .popover)
        }
        if appearance?.name != name { appearance = name.flatMap { NSAppearance(named: $0) } }
        if effect.material != material { effect.material = material }
        let sharing: NSWindow.SharingType = settings.hideFromScreenCapture ? .none : .readOnly
        if sharingType != sharing { sharingType = sharing }
    }

    func setEditing(_ editing: Bool) {
        if ignoresMouseEvents == editing { ignoresMouseEvents = !editing }
        if editing, dragView == nil {
            let surface = DragSurface(frame: effect.bounds)
            surface.autoresizingMask = [.width, .height]
            surface.onDrag = { [weak self] origin in
                guard let self else { return }
                self.onDrag?(self, origin)
            }
            surface.onEnd = { [weak self] in
                guard let self else { return }
                self.onDragEnd?(self)
            }
            effect.addSubview(surface)
            dragView = surface
        } else if !editing, let dragView {
            dragView.removeFromSuperview()
            self.dragView = nil
        }
    }
}

/// Reports when SwiftUI changes the content's ideal size, so the panel can follow it.
final class SizingHostingView: NSHostingView<AnyView> {
    var onResize: (() -> Void)?
    private var resizePending = false

    required init(rootView: AnyView) {
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        guard !resizePending else { return }
        resizePending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.resizePending = false
                self?.onResize?()
            }
        }
    }
}

/// Covers a widget in edit mode: a dashed outline, an open-hand pointer, and dragging.
final class DragSurface: NSView {
    var onDrag: ((CGPoint) -> Void)?
    var onEnd: (() -> Void)?
    private var startPointer = CGPoint.zero
    private var startOrigin = CGPoint.zero

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { NSCursor.openHand.set() }
    override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }

    override func mouseDown(with event: NSEvent) {
        startPointer = NSEvent.mouseLocation
        startOrigin = window?.frame.origin ?? .zero
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        let p = NSEvent.mouseLocation
        onDrag?(CGPoint(x: startOrigin.x + p.x - startPointer.x, y: startOrigin.y + p.y - startPointer.y))
    }

    override func mouseUp(with event: NSEvent) {
        NSCursor.openHand.set()
        onEnd?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = HUDMetrics.cornerRadius - 1.5
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: r, yRadius: r)
        NSColor.controlAccentColor.withAlphaComponent(0.10).setFill()
        path.fill()
        path.lineWidth = 1.5
        path.setLineDash([5, 4], count: 2, phase: 0)
        NSColor.white.withAlphaComponent(0.75).setStroke()
        path.stroke()
    }
}

extension NSScreen {
    /// The display's Core Graphics number, which stays the same while it is connected.
    fileprivate var hudDisplayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

extension NSImage {
    /// A stretchable rounded rectangle, for masking NSVisualEffectView corners.
    static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
