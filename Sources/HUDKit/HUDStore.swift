import Foundation
import Observation

/// HUD-wide preferences.
public struct HUDSettings: Codable, Equatable, Sendable {
    public enum Activation: String, Codable, CaseIterable, Sendable {
        /// Press the shortcut to show the widgets, press again to hide them.
        case toggle
        /// The widgets show while the shortcut is held down.
        case hold
    }

    public enum Appearance: String, Codable, CaseIterable, Sendable {
        case dark, light, system
    }

    public enum Display: String, Codable, CaseIterable, Sendable {
        /// The display the pointer is on when the HUD opens.
        case withCursor
        /// The display with the menu bar.
        case main
    }

    public var isEnabled = true
    public var hotKey = KeyCombo.defaultToggle
    public var activation = Activation.toggle
    public var showAtLaunch = false
    /// Opacity of the widgets when the pointer is far away, 0.3...1.
    public var opacity = 0.92
    /// Widgets fade as the pointer comes close and nearly vanish under it.
    public var fadeNearCursor = true
    /// How far away (points) the fade starts.
    public var fadeDistance = 110.0
    public var appearance = Appearance.dark
    public var display = Display.withCursor
    /// Keep the widgets out of screenshots, recordings and screen sharing.
    public var hideFromScreenCapture = false

    public init() {}
}

/// Saved state of one widget.
public struct WidgetState: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    /// Only the features the user changed from their default.
    public var features: [String: Bool] = [:]
    public var options: [String: String] = [:]
    public var position: HUDPosition?

    public init(isEnabled: Bool) {
        self.isEnabled = isEnabled
    }
}

/// The HUD's saved settings and per-widget state (UserDefaults, saved shortly after changes).
@MainActor @Observable
public final class HUDStore {
    public static let shared = HUDStore()

    public var settings: HUDSettings {
        didSet { if settings != oldValue { scheduleSave() } }
    }

    public private(set) var widgets: [String: WidgetState] {
        didSet { if widgets != oldValue { scheduleSave() } }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var infos: [String: WidgetInfo] = [:]
    @ObservationIgnored private var saveWork: DispatchWorkItem?

    static let settingsKey = "hud.settings"
    static let widgetsKey = "hud.widgets"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = defaults.data(forKey: Self.settingsKey).flatMap { decodeMerged($0, over: HUDSettings()) } ?? HUDSettings()
        widgets = defaults.data(forKey: Self.widgetsKey)
            .flatMap { try? JSONDecoder().decode([String: WidgetState].self, from: $0) } ?? [:]
    }

    func didRegister(_ info: WidgetInfo) {
        infos[info.id] = info
    }

    public func state(for id: String) -> WidgetState {
        widgets[id] ?? WidgetState(isEnabled: infos[id]?.isEnabledByDefault ?? false)
    }

    public func isEnabled(_ id: String) -> Bool { state(for: id).isEnabled }

    public func setEnabled(_ id: String, _ on: Bool) {
        update(id) { $0.isEnabled = on }
    }

    public func enabledFeatures(for info: WidgetInfo) -> Set<String> {
        let saved = state(for: info.id).features
        return Set(info.features.filter { saved[$0.id] ?? $0.isOnByDefault }.map(\.id))
    }

    public func setFeature(_ feature: String, on: Bool, widget id: String) {
        let byDefault = infos[id]?.features.first { $0.id == feature }?.isOnByDefault
        update(id) { $0.features[feature] = on == byDefault ? nil : on }
    }

    public func setOption(_ key: String, _ value: String?, widget id: String) {
        update(id) { $0.options[key] = value }
    }

    public func position(for id: String) -> HUDPosition? { widgets[id]?.position }

    public func setPosition(_ position: HUDPosition?, for id: String) {
        update(id) { $0.position = position }
    }

    /// Puts every widget back where it started.
    public func resetLayout() {
        for id in widgets.keys { widgets[id]?.position = nil }
    }

    public func makeContext(for kind: WidgetKind, placement: WidgetPlacement) -> WidgetContext {
        WidgetContext(info: kind.info, placement: placement, store: self)
    }

    private func update(_ id: String, _ change: (inout WidgetState) -> Void) {
        var s = state(for: id)
        change(&s)
        widgets[id] = s
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    public func saveNow() {
        saveWork?.cancel()
        saveWork = nil
        let encoder = JSONEncoder()
        if let data = try? encoder.encode(settings) { defaults.set(data, forKey: Self.settingsKey) }
        if let data = try? encoder.encode(widgets) { defaults.set(data, forKey: Self.widgetsKey) }
    }
}

/// Decodes saved JSON on top of the defaults, so settings added in later versions get their
/// default value instead of making the whole saved blob unreadable.
func decodeMerged<T: Codable>(_ data: Data, over defaults: T) -> T? {
    guard let base = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(defaults))) as? [String: Any],
          let saved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let merged = try? JSONSerialization.data(withJSONObject: base.merging(saved) { _, new in new })
    else { return nil }
    return try? JSONDecoder().decode(T.self, from: merged)
}

/// Pure layout maths, kept separate so it can be unit tested.
public enum HUDGeometry {
    /// Gap between widgets and the screen edges.
    public static let margin: CGFloat = 12

    public static func frame(for position: HUDPosition, size: CGSize, in area: CGRect) -> CGRect {
        let fx = CGFloat(min(max(position.x, 0), 1)), fy = CGFloat(min(max(position.y, 0), 1))
        let x = area.minX + fx * max(0, area.width - size.width)
        let y = area.maxY - size.height - fy * max(0, area.height - size.height)
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    public static func position(for frame: CGRect, in area: CGRect) -> HUDPosition {
        let freeX = area.width - frame.width, freeY = area.height - frame.height
        let fx = freeX > 0 ? (frame.minX - area.minX) / freeX : 0
        let fy = freeY > 0 ? (area.maxY - frame.maxY) / freeY : 0
        return HUDPosition(x: Double(min(max(fx, 0), 1)), y: Double(min(max(fy, 0), 1)))
    }

    /// Slides `frame` up or down, away from the screen edge it starts at, until it keeps a
    /// `margin` gap from every frame in `others`. Returns `frame` unchanged when there's no room
    /// for that inside `area`.
    public static func clear(_ frame: CGRect, of others: [CGRect], in area: CGRect, downward: Bool) -> CGRect {
        // A hair under the margin, so frames exactly a margin apart count as clear.
        let gap = margin - 0.5
        var moved = frame
        for _ in 0...others.count {
            guard let hit = others.first(where: { $0.insetBy(dx: -gap, dy: -gap).intersects(moved) })
            else { return moved }
            moved.origin.y = downward ? hit.minY - margin - moved.height : hit.maxY + margin
            if moved.minY < area.minY || moved.maxY > area.maxY { return frame }
        }
        return frame
    }

    /// Distance from a point to the nearest edge of a rectangle (0 inside it).
    public static func distance(from p: CGPoint, to r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX)
        let dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }

    /// 1 when the pointer is `far` or further away, easing down to `floor` at `near`.
    public static func fadeFactor(distance d: CGFloat, near: CGFloat, far: CGFloat, floor: CGFloat) -> CGFloat {
        guard far > near else { return d > near ? 1 : floor }
        let t = min(max((d - near) / (far - near), 0), 1)
        let eased = t * t * (3 - 2 * t)
        return floor + (1 - floor) * eased
    }

    /// Moves a frame being dragged onto nearby edges of the screen area and of other widgets
    /// (aligned or side by side with a `margin` gap), then keeps it inside `bounds`.
    public static func snap(_ frame: CGRect, area: CGRect, bounds: CGRect, others: [CGRect],
                            threshold: CGFloat = 10) -> CGRect {
        let w = frame.width, h = frame.height
        var xs = [area.minX, area.maxX - w, area.midX - w / 2]
        var ys = [area.minY, area.maxY - h]
        for o in others {
            xs += [o.minX, o.maxX - w, o.maxX + margin, o.minX - margin - w]
            ys += [o.minY, o.maxY - h, o.maxY + margin, o.minY - margin - h]
        }
        func nearest(_ v: CGFloat, _ candidates: [CGFloat]) -> CGFloat {
            var best = v, bestDistance = threshold + 1
            for c in candidates where abs(c - v) <= threshold && abs(c - v) < bestDistance {
                best = c
                bestDistance = abs(c - v)
            }
            return best
        }
        var x = nearest(frame.minX, xs), y = nearest(frame.minY, ys)
        x = min(max(x, bounds.minX), max(bounds.minX, bounds.maxX - w))
        y = min(max(y, bounds.minY), max(bounds.minY, bounds.maxY - h))
        return CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h)
    }
}
