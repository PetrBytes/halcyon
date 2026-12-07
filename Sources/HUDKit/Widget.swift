import SwiftUI

// HUDKit: the widget API behind Halcyon's floating widget HUD.
//
// A widget is a type that describes itself (`info`) and builds a SwiftUI view from a
// `WidgetContext`. The context tells the view which of its features the user switched on,
// stores small per-widget options, and says where the view is shown:
//  - `.hud`: in the floating HUD. Always click-through, so don't rely on buttons there.
//  - `.app`: in the app window (settings previews), where controls work.
//
//     struct ClockWidget: HUDWidget {
//         static let info = WidgetInfo(
//             id: "example.clock", title: "Clock", symbol: "clock",
//             summary: "The time, big.",
//             features: [WidgetFeature("seconds", "Show seconds", on: false)])
//
//         static func content(_ ctx: WidgetContext) -> some View {
//             HUDCard("Clock", symbol: "clock") {
//                 Text(Date.now, style: .time).font(.title)
//             }
//         }
//     }
//
//     WidgetRegistry.shared.register(ClockWidget.self)
//
// Performance rules: the HUD builds a widget's view only while it is on screen and throws the
// view away two seconds after the HUD hides (so quick toggles reuse it), so a data source tied
// to the view's lifetime (for example `.task { await SomeMonitor.shared.demand() }`) costs
// nothing while the HUD is hidden. Don't animate values that change every second: an implicit
// animation redraws the panel at the display's refresh rate (see `HUDMeter`). Draw icons from
// `NSWorkspace` through `NSImage.bitmap(points:)`.

/// One switchable part of a widget, shown as a toggle in the app's Widgets settings.
public struct WidgetFeature: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let isOnByDefault: Bool

    public init(_ id: String, _ title: String, on isOnByDefault: Bool = true) {
        self.id = id
        self.title = title
        self.isOnByDefault = isOnByDefault
    }
}

/// Where a widget sits on screen, as fractions of the free space: x 0 = left edge, 1 = right
/// edge; y 0 = top edge, 1 = bottom edge. Widgets stay flush with the edges they were snapped
/// to on any display size.
public struct HUDPosition: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let topLeft = HUDPosition(x: 0, y: 0)
    public static let topRight = HUDPosition(x: 1, y: 0)
    public static let bottomLeft = HUDPosition(x: 0, y: 1)
    public static let bottomRight = HUDPosition(x: 1, y: 1)
    public static let topCenter = HUDPosition(x: 0.5, y: 0)
}

/// What the app needs to know about a widget before showing it.
public struct WidgetInfo: Identifiable, Sendable {
    /// Stable, reverse-DNS style: "halcyon.fans", "integrations.spotify". Settings are saved under it.
    public let id: String
    public let title: String
    /// SF Symbol name.
    public let symbol: String
    /// One line for the Widgets settings list.
    public let summary: String
    public let features: [WidgetFeature]
    /// Width in points. The height follows the content.
    public let width: CGFloat
    public let isEnabledByDefault: Bool
    /// Where the widget appears before the user moves it.
    public let defaultPosition: HUDPosition

    public init(id: String, title: String, symbol: String, summary: String,
                features: [WidgetFeature] = [], width: CGFloat = 260,
                enabledByDefault: Bool = false, defaultPosition: HUDPosition = .topCenter) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.summary = summary
        self.features = features
        self.width = width
        self.isEnabledByDefault = enabledByDefault
        self.defaultPosition = defaultPosition
    }
}

/// Where a widget's view is being shown.
public enum WidgetPlacement: Sendable {
    /// The floating HUD: click-through, glass background supplied by the panel.
    case hud
    /// The app window: interactive, the card draws its own background.
    case app
}

/// A widget type. Conform, then `WidgetRegistry.shared.register(MyWidget.self)`.
public protocol HUDWidget {
    associatedtype Content: View
    associatedtype Settings: View = EmptyView

    static var info: WidgetInfo { get }

    /// The widget itself. Read features with `context.isOn(_:)`.
    @MainActor @ViewBuilder static func content(_ context: WidgetContext) -> Content

    /// Optional extra settings, shown under the feature toggles in the app's Widgets settings.
    @MainActor @ViewBuilder static func settings(_ context: WidgetContext) -> Settings
}

extension HUDWidget where Settings == EmptyView {
    @MainActor public static func settings(_ context: WidgetContext) -> EmptyView { EmptyView() }
}

/// A registered widget, type-erased so different widgets can live in one list.
public struct WidgetKind: Identifiable {
    public let info: WidgetInfo
    public var id: String { info.id }
    public let makeContent: @MainActor (WidgetContext) -> AnyView
    public let makeSettings: (@MainActor (WidgetContext) -> AnyView)?

    public init<W: HUDWidget>(_ type: W.Type) {
        info = W.info
        makeContent = { (context: WidgetContext) -> AnyView in AnyView(W.content(context)) }
        if W.Settings.self == EmptyView.self {
            makeSettings = nil
        } else {
            makeSettings = { (context: WidgetContext) -> AnyView in AnyView(W.settings(context)) }
        }
    }

    /// For widgets built from closures, e.g. several instances of one view with different ids.
    public init(info: WidgetInfo,
                content: @escaping @MainActor (WidgetContext) -> AnyView,
                settings: (@MainActor (WidgetContext) -> AnyView)? = nil) {
        self.info = info
        self.makeContent = content
        self.makeSettings = settings
    }
}

/// Every widget the app knows about, in the order they were registered.
@MainActor
public final class WidgetRegistry {
    public static let shared = WidgetRegistry()

    public private(set) var kinds: [WidgetKind] = []

    public func register<W: HUDWidget>(_ type: W.Type) {
        register(WidgetKind(type))
    }

    public func register(_ types: [any HUDWidget.Type]) {
        for type in types { register(type) }
    }

    /// Registering an id again replaces the earlier widget.
    public func register(_ kind: WidgetKind) {
        if let i = kinds.firstIndex(where: { $0.id == kind.id }) {
            kinds[i] = kind
        } else {
            kinds.append(kind)
        }
        HUDStore.shared.didRegister(kind.info)
    }

    public func kind(_ id: String) -> WidgetKind? {
        kinds.first { $0.id == id }
    }
}

/// What a widget's view gets: its feature switches, its options, and where it is shown.
@MainActor
public final class WidgetContext {
    public let info: WidgetInfo
    public let placement: WidgetPlacement
    private let store: HUDStore

    init(info: WidgetInfo, placement: WidgetPlacement, store: HUDStore) {
        self.info = info
        self.placement = placement
        self.store = store
    }

    /// False in the HUD, which never takes clicks. Hide or disable controls when false.
    public var isInteractive: Bool { placement == .app }

    public var enabledFeatures: Set<String> { store.enabledFeatures(for: info) }

    public func isOn(_ feature: String) -> Bool { enabledFeatures.contains(feature) }

    public func set(_ feature: String, on: Bool) {
        store.setFeature(feature, on: on, widget: info.id)
    }

    /// A small saved string for this widget (note text, a chosen colour, a sort order).
    public func option(_ key: String) -> String? { store.state(for: info.id).options[key] }

    public func setOption(_ key: String, _ value: String?) {
        store.setOption(key, value, widget: info.id)
    }

    /// A SwiftUI binding to an option, for text fields and pickers in `settings`.
    public func binding(_ key: String, default fallback: String = "") -> Binding<String> {
        Binding(get: { self.option(key) ?? fallback },
                set: { self.setOption(key, $0) })
    }

    /// Opens the app window on this widget's settings (for "Set up" buttons).
    public func openSettings() {
        HUDController.shared.openSettings?(info.id)
    }
}
