import AppKit
import SwiftUI

/// Shared measurements, so every widget looks like it belongs to the same set.
public enum HUDMetrics {
    public static let cornerRadius: CGFloat = 16
    public static let titleSize: CGFloat = 11
    public static let bodySize: CGFloat = 13
}

/// Who draws a widget's background.
public enum HUDChrome: Sendable {
    /// The HUD panel draws the frosted glass behind the card.
    case panel
    /// The card draws its own material (app window, menu bar panel).
    case standalone
}

private struct HUDChromeKey: EnvironmentKey {
    static let defaultValue = HUDChrome.standalone
}

extension EnvironmentValues {
    public var hudChrome: HUDChrome {
        get { self[HUDChromeKey.self] }
        set { self[HUDChromeKey.self] = newValue }
    }

    /// The cards' colours. The app sets them for its theme; the default is plain glass.
    public var hudAppearance: HUDAppearance {
        get { self[HUDAppearanceKey.self] }
        set { self[HUDAppearanceKey.self] = newValue }
    }
}

/// Colours for the widget cards: a wash over the glass, the edge, and the header icons. All
/// static, so a themed card costs no more to draw than a plain one.
public struct HUDAppearance: Equatable, Sendable {
    /// Header icons (a card's own `tint` wins); nil keeps them grey like the title.
    public var accent: Color?
    /// A gradient over the glass, top to bottom; nil for the plain dark wash.
    public var washTop: Color?
    public var washBottom: Color?
    /// The card's edge; nil for a faint white line.
    public var border: Color?
    /// Meters and graphs that don't pick their own colour.
    public var meter: Color

    public init(accent: Color? = nil, washTop: Color? = nil, washBottom: Color? = nil,
                border: Color? = nil, meter: Color = Palette.cyan) {
        self.accent = accent
        self.washTop = washTop
        self.washBottom = washBottom
        self.border = border
        self.meter = meter
    }

    /// Frosted glass, grey headers.
    public static let plain = HUDAppearance()
}

private struct HUDAppearanceKey: EnvironmentKey {
    static let defaultValue = HUDAppearance.plain
}

/// The standard widget card: an optional small-caps header with a trailing accessory, then
/// your content. Use it for every widget so the HUD looks consistent.
public struct HUDCard<Content: View, Accessory: View>: View {
    private let title: String?
    private let symbol: String?
    private let tint: Color?
    private let content: Content
    private let accessory: Accessory
    @Environment(\.hudChrome) private var chrome
    @Environment(\.hudAppearance) private var appearance
    @Environment(\.colorScheme) private var colorScheme

    public init(_ title: String? = nil, symbol: String? = nil, tint: Color? = nil,
                @ViewBuilder content: () -> Content, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
        self.content = content()
        self.accessory = accessory()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: HUDMetrics.cornerRadius, style: .circular)
        VStack(alignment: .leading, spacing: 9) {
            if title != nil || symbol != nil {
                HStack(spacing: 6) {
                    if let symbol {
                        let iconColor = tint ?? appearance.accent
                        Image(systemName: symbol).font(.system(size: HUDMetrics.titleSize, weight: .semibold))
                            .foregroundStyle(iconColor.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
                    }
                    if let title {
                        Text(title.uppercased())
                            .font(.system(size: HUDMetrics.titleSize, weight: .semibold))
                            .tracking(0.7)
                    }
                    Spacer(minLength: 6)
                    accessory.font(.system(size: HUDMetrics.titleSize, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            content
        }
        .font(.system(size: HUDMetrics.bodySize))
        .padding(.horizontal, 14)
        .padding(.top, 11)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                if chrome == .standalone { shape.fill(.regularMaterial) }
                if let tint {
                    shape.fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.30))
                } else if let top = appearance.washTop, let bottom = appearance.washBottom {
                    shape.fill(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom))
                } else if chrome == .panel {
                    shape.fill(Color.black.opacity(colorScheme == .dark ? 0.12 : 0.02))
                }
                shape.strokeBorder(appearance.border ?? Color.white.opacity(colorScheme == .dark ? 0.10 : 0.35),
                                   lineWidth: 1)
            }
        }
        .clipShape(shape)
        .shadow(color: .black.opacity(chrome == .standalone ? 0.18 : 0), radius: 10, y: 4)
    }
}

extension HUDCard where Accessory == EmptyView {
    public init(_ title: String? = nil, symbol: String? = nil, tint: Color? = nil,
                @ViewBuilder content: () -> Content) {
        self.init(title, symbol: symbol, tint: tint, content: content, accessory: { EmptyView() })
    }
}

/// A slim capsule meter, 0...1.
///
/// Not animated on purpose: values arrive about once a second, and an implicit animation would
/// redraw the HUD at the display's refresh rate (120 Hz on ProMotion) for half of every second,
/// in Halcyon and in the WindowServer, which re-blurs what is behind the panel each frame.
public struct HUDMeter: View {
    private let value: Double
    private let tint: Color?
    @Environment(\.hudAppearance) private var appearance

    /// `tint` nil takes the appearance's meter colour.
    public init(_ value: Double, tint: Color? = nil) {
        self.value = value
        self.tint = tint
    }

    public var body: some View {
        // A shape that sizes its own fill: no GeometryReader, so a new value only redraws it.
        Capsule().fill(Color.primary.opacity(0.12))
            .overlay(MeterFill(fraction: value).fill((tint ?? appearance.meter).gradient))
            .frame(height: 6)
    }
}

/// The filled part of a meter: a capsule from the leading edge. Sizes itself from the space
/// it is given, so meters need no GeometryReader and a new value only redraws the shape.
public struct MeterFill: Shape {
    public var fraction: Double
    /// The narrowest it gets; nil keeps a small dot (most of the bar's height) at zero.
    public var minimumWidth: CGFloat?

    public init(fraction: Double, minimumWidth: CGFloat? = nil) {
        self.fraction = fraction
        self.minimumWidth = minimumWidth
    }

    public func path(in rect: CGRect) -> Path {
        let width = max(minimumWidth ?? rect.height * 0.8, rect.width * min(max(fraction, 0), 1))
        guard width > 0 else { return Path() }
        return Capsule().path(in: CGRect(x: rect.minX, y: rect.minY, width: width, height: rect.height))
    }
}

/// The filled part of a vertical bar, from the bottom (per-core CPU bars).
public struct BarFill: Shape {
    public var fraction: Double
    public var cornerRadius: CGFloat

    public init(fraction: Double, cornerRadius: CGFloat = 1.5) {
        self.fraction = fraction
        self.cornerRadius = cornerRadius
    }

    public func path(in rect: CGRect) -> Path {
        let height = max(cornerRadius, rect.height * min(max(fraction, 0), 1))
        return RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .path(in: CGRect(x: rect.minX, y: rect.maxY - height, width: rect.width, height: height))
    }
}

/// A filled line chart for recent values (oldest first), drawn in one Canvas pass.
public struct HUDSparkline: View {
    private let values: [Double]
    private let maxValue: Double
    private let explicitTint: Color?
    @Environment(\.hudAppearance) private var appearance

    /// `tint` nil takes the appearance's meter colour.
    public init(_ values: [Double], max maxValue: Double = 1, tint: Color? = nil) {
        self.values = values
        self.maxValue = maxValue
        self.explicitTint = tint
    }

    public var body: some View {
        let tint = explicitTint ?? appearance.meter
        Canvas { context, size in
            guard values.count > 1, maxValue > 0 else { return }
            let step = size.width / CGFloat(values.count - 1)
            var line = Path()
            for (i, v) in values.enumerated() {
                let y = size.height - 1 - CGFloat(min(max(v / maxValue, 0), 1)) * (size.height - 2)
                let point = CGPoint(x: CGFloat(i) * step, y: y)
                if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(Gradient(colors: [tint.opacity(0.35), tint.opacity(0)]),
                                                     startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
        .frame(height: 22)
    }
}

/// A small labelled value tile, e.g. "CPU 58°".
public struct HUDStat: View {
    private let label: String
    private let value: String
    private let tint: Color?

    public init(_ label: String, _ value: String, tint: Color? = nil) {
        self.label = label
        self.value = value
        self.tint = tint
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 15, weight: .semibold)).monospacedDigit()
                .foregroundStyle(tint ?? .primary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

/// "Needs permission" / "needs setup" state. In the click-through HUD the button can't be
/// pressed, so it is replaced by a hint to finish setup in the app.
public struct HUDPlaceholder: View {
    private let symbol: String
    private let title: String
    private let message: String
    private let actionTitle: String?
    private let action: (() -> Void)?
    @Environment(\.hudChrome) private var chrome

    public init(symbol: String = "lock", title: String, message: String,
                actionTitle: String? = nil, action: (() -> Void)? = nil) {
        self.symbol = symbol
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: symbol).font(.system(size: 13, weight: .semibold))
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                if chrome == .panel {
                    Text("Finish setting this up in Halcyon › Widgets.")
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                } else {
                    Button(actionTitle, action: action).controlSize(.small).padding(.top, 2)
                }
            }
        }
    }
}

/// A button that records a new shortcut: click it, then press the keys. Esc cancels.
public struct HotKeyRecorder: View {
    @Binding private var combo: KeyCombo
    @State private var recording = false
    @State private var monitor: Any?

    public init(combo: Binding<KeyCombo>) {
        _combo = combo
    }

    public var body: some View {
        Button {
            recording ? stop() : start()
        } label: {
            Text(recording ? "Press a shortcut…" : combo.display)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .frame(minWidth: 110)
        }
        .help("Click, then press the shortcut to use. It needs ⌘, ⌥ or ⌃, or a function key.")
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        GlobalHotKey.suspendAll()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                if event.keyCode == 53 {   // Esc
                    stop()
                } else if let newCombo = KeyCombo(event: event) {
                    combo = newCombo
                    stop()
                }
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { GlobalHotKey.resumeAll() }
        recording = false
    }
}
