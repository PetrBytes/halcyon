import AppKit
import SwiftUI

/// A borderless panel that floats over every app, even full-screen ones, and takes the
/// keyboard without activating Halcyon. The app the person was using stays in front, so a
/// paste lands where they were typing. Used by the clipboard menu and the quick menu.
final class FloatingPanel: NSPanel {
    /// The panel stopped being the key window: a click somewhere else, or another app.
    var onResignKey: (() -> Void)?

    private let host: NSHostingView<AnyView>

    init(rootView: AnyView, cornerRadius: CGFloat = 14) {
        host = NSHostingView(rootView: rootView)
        super.init(contentRect: CGRect(x: 0, y: 0, width: 320, height: 200),
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .utilityWindow

        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active   // stay frosted: Halcyon itself is never the active app here
        effect.maskImage = Self.roundedMask(radius: cornerRadius)
        contentView = effect
        host.autoresizingMask = [.width, .height]
        effect.addSubview(host)
        fitToContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    /// Sizes the panel to its SwiftUI content.
    func fitToContent() {
        let size = host.fittingSize
        setContentSize(CGSize(width: max(80, size.width.rounded(.up)), height: max(40, size.height.rounded(.up))))
        host.frame = contentView?.bounds ?? .zero
    }

    /// Puts the panel next to `point` (screen coordinates, origin bottom left), opening
    /// towards the middle of the screen and staying inside its visible area.
    func place(near point: CGPoint, gap: CGFloat = 6) {
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = frame.size
        var x = point.x + gap
        var y = point.y - size.height - gap
        if x + size.width > visible.maxX { x = point.x - size.width - gap }
        if y < visible.minY { y = point.y + gap }
        x = min(max(x, visible.minX + 4), visible.maxX - size.width - 4)
        y = min(max(y, visible.minY + 4), visible.maxY - size.height - 4)
        setFrameOrigin(CGPoint(x: x.rounded(), y: y.rounded()))
    }

    /// Puts the panel in a corner of `screen`'s visible area.
    func place(in corner: ScreenCorner, of screen: NSScreen, inset: CGFloat = 8) {
        let visible = screen.visibleFrame
        let size = frame.size
        let x = corner.isLeft ? visible.minX + inset : visible.maxX - size.width - inset
        let y = corner.isTop ? visible.maxY - size.height - inset : visible.minY + inset
        setFrameOrigin(CGPoint(x: x.rounded(), y: y.rounded()))
    }

    /// Shows the panel and gives it the keyboard, without bringing Halcyon to the front.
    func present() {
        makeKeyAndOrderFront(nil)
        orderFrontRegardless()
    }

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

/// A corner of the screen, for the hot corner and where the quick menu opens.
enum ScreenCorner: String, CaseIterable, Identifiable {
    case topLeft, topRight, bottomLeft, bottomRight

    var id: String { rawValue }
    var isLeft: Bool { self == .topLeft || self == .bottomLeft }
    var isTop: Bool { self == .topLeft || self == .topRight }

    var title: String {
        switch self {
        case .topLeft: return "Top left"
        case .topRight: return "Top right"
        case .bottomLeft: return "Bottom left"
        case .bottomRight: return "Bottom right"
        }
    }

    /// The Dock's own hot corner setting for this corner (`defaults read com.apple.dock`).
    var dockKey: String {
        switch self {
        case .topLeft: return "wvous-tl-corner"
        case .topRight: return "wvous-tr-corner"
        case .bottomLeft: return "wvous-bl-corner"
        case .bottomRight: return "wvous-br-corner"
        }
    }

    /// True when macOS's own Hot Corners already does something in this corner.
    var hasSystemAction: Bool {
        let value = UserDefaults(suiteName: "com.apple.dock")?.integer(forKey: dockKey) ?? 0
        return value > 1   // 0 and 1 both mean nothing
    }

    /// Which corner of `frame` the point is in, if it is within `tolerance` of one.
    static func corner(of point: CGPoint, in frame: CGRect, tolerance: CGFloat = 2) -> ScreenCorner? {
        let left = point.x <= frame.minX + tolerance
        let right = point.x >= frame.maxX - 1 - tolerance
        let bottom = point.y <= frame.minY + tolerance
        let top = point.y >= frame.maxY - 1 - tolerance
        switch (left, right, top, bottom) {
        case (true, _, true, _): return .topLeft
        case (_, true, true, _): return .topRight
        case (true, _, _, true): return .bottomLeft
        case (_, true, _, true): return .bottomRight
        default: return nil
        }
    }
}
