import AppKit
import HUDKit
import SwiftUI
import SystemMetrics
import UniformTypeIdentifiers

// Building blocks for the menu bar panel: visibility-driven sampling, module cards, charts,
// meters and rows. Everything is flat fills and simple paths with no implicit animation, so
// a panel full of live numbers redraws for next to nothing.

// MARK: - Sampling only while the panel is open

/// Whether the menu bar panel is open (or closed less than `MenuBarPanel.linger` ago).
///
/// Kept outside SwiftUI on purpose. SwiftUI keeps a closed panel's views but doesn't update
/// them until the panel opens again, so state, environment values and `onChange` in there
/// can't stop anything when it closes: the app went on redrawing and sampling for a panel
/// nobody could see. `MenuBarPanel` sets this straight from its window's notifications.
@MainActor
enum PanelPresence {
    private(set) static var isOpen = false
    private static let changed = Notification.Name("HalcyonPanelPresenceChanged")

    static func set(_ open: Bool) {
        guard open != isOpen else { return }
        isOpen = open
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// Returns at the next open or close, or when the task is cancelled.
    static func nextChange() async {
        for await _ in NotificationCenter.default.notifications(named: changed) { return }
    }
}

private struct SamplingModifier<M: Monitor>: ViewModifier {
    let monitor: M

    func body(content: Content) -> some View {
        content.task {
            // Runs for as long as the view exists; samples only while the panel is open.
            while !Task.isCancelled {
                if PanelPresence.isOpen {
                    let sampling = Task { await monitor.demand() }
                    await PanelPresence.nextChange()
                    sampling.cancel()
                } else {
                    await PanelPresence.nextChange()
                }
            }
        }
    }
}

extension View {
    /// Keeps `monitor` sampling while this view is in the open menu bar panel.
    func sampling<M: Monitor>(_ monitor: M) -> some View { modifier(SamplingModifier(monitor: monitor)) }
}

/// Reports whether the hosting window is actually on screen. A MenuBarExtra panel keeps its
/// SwiftUI views alive after it closes, so this, not onDisappear, is what stops sampling.
struct WindowVisibilityReader: NSViewRepresentable {
    /// Show and hide the window at once, without AppKit's zoom-and-fade: opening and closing
    /// the menu bar panel quickly then costs a fraction of the work (and it feels like a menu).
    var instant = false
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.instant = instant
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) { view.onChange = onChange }

    final class ReaderView: NSView {
        var instant = false
        var onChange: (@MainActor (Bool) -> Void)?
        private var observers: [NSObjectProtocol] = []
        private var last: Bool?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            for o in observers { NotificationCenter.default.removeObserver(o) }
            observers.removeAll()
            guard let window else { report(false); return }
            if instant, window.animationBehavior != .none { window.animationBehavior = .none }
            let names: [Notification.Name] = [NSWindow.didChangeOcclusionStateNotification,
                                              NSWindow.willCloseNotification,
                                              NSWindow.didBecomeKeyNotification]
            for name in names {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
                    [weak self] note in
                    MainActor.assumeIsolated {
                        guard let self, let window = self.window else { return }
                        self.report(note.name != NSWindow.willCloseNotification
                                    && window.isVisible && window.occlusionState.contains(.visible))
                    }
                })
            }
            report(window.isVisible && window.occlusionState.contains(.visible))
        }

        private func report(_ visible: Bool) {
            guard visible != last else { return }
            last = visible
            let callback = onChange
            // Not during a view update: SwiftUI state changes go on the next turn of the run loop.
            Task { @MainActor in callback?(visible) }
        }

    }
}

// MARK: - Module card

/// A rounded module in the panel: a title row (symbol, title, optional trailing accessory)
/// over its content.
struct PanelModule<Content: View, Accessory: View>: View {
    let title: String
    var symbol: String?
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content
    @Environment(\.branded) private var branded

    init(_ title: String, symbol: String? = nil,
         @ViewBuilder content: () -> Content,
         @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.symbol = symbol
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                }
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                accessory
            }
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if branded {
                CardSurface(cornerRadius: 14)
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.panelModuleFill)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
            }
        }
    }
}

extension PanelModule where Accessory == EmptyView {
    init(_ title: String, symbol: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, symbol: symbol, content: content, accessory: { EmptyView() })
    }
}

extension Theme {
    /// Module surface on the panel's translucent background.
    static let panelModuleFill = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.06) : NSColor(white: 1, alpha: 0.6)
    })
    /// A tile inside a module (temperature tiles, disk chips).
    static let panelTileFill = Color.primary.opacity(0.055)
}

// MARK: - Charts

/// The last minute of values as a filled line, newest on the right. `values` are 0...1.
struct Sparkline: View {
    var values: [Double]
    var capacity = 60
    var tint: Color = .accentColor

    var body: some View {
        ZStack {
            SparkShape(values: values, capacity: capacity, closed: true)
                .fill(LinearGradient(colors: [tint.opacity(0.28), tint.opacity(0.02)], startPoint: .top, endPoint: .bottom))
            SparkShape(values: values, capacity: capacity, closed: false)
                .stroke(tint, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        }
    }
}

/// Two series on one scale (disk read and write).
struct DualSparkline: View {
    var first: [Double]
    var second: [Double]
    var capacity = 60
    var firstTint: Color
    var secondTint: Color

    var body: some View {
        ZStack {
            SparkShape(values: first, capacity: capacity, closed: false)
                .stroke(firstTint, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            SparkShape(values: second, capacity: capacity, closed: false)
                .stroke(secondTint, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        }
    }
}

struct SparkShape: Shape {
    var values: [Double]
    var capacity: Int
    var closed: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard values.count > 1 else { return path }
        let step = rect.width / CGFloat(max(capacity - 1, 1))
        let startX = rect.maxX - CGFloat(values.count - 1) * step
        let inset: CGFloat = 1   // keep the stroke inside the box at 0 % and 100 %
        func point(_ i: Int) -> CGPoint {
            let v = CGFloat(min(max(values[i], 0), 1))
            return CGPoint(x: startX + CGFloat(i) * step, y: rect.maxY - inset - v * (rect.height - 2 * inset))
        }
        path.move(to: point(0))
        for i in 1..<values.count { path.addLine(to: point(i)) }
        if closed {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: startX, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}

/// A chart area with a dashed top reference line labelled with the scale ("100%", "500 MB/s").
struct ChartBox<Content: View>: View {
    var scale: String
    var height: CGFloat = 34
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 5) {
                Text(scale).font(.system(size: 9, weight: .medium).monospacedDigit()).foregroundStyle(.tertiary)
                DashedLine().stroke(style: StrokeStyle(lineWidth: 1, dash: [2, 3])).foregroundStyle(.quaternary)
                    .frame(height: 1)
            }
            content.frame(height: height)
        }
    }
}

struct DashedLine: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return p
    }
}

/// Rounds a byte rate up to a tidy chart scale: 1, 2, 5, 10, 20, 50... MB/s.
func chartScale(forPeak peak: Double, minimum: Double = 1_000_000) -> Double {
    guard peak.isFinite, peak > minimum else { return minimum }
    var scale = minimum
    let steps = [1.0, 2.0, 5.0]
    var exponent = 0.0
    while scale < peak {
        for s in steps {
            scale = s * minimum * pow(10, exponent)
            if scale >= peak { return scale }
        }
        exponent += 1
    }
    return scale
}

// MARK: - Rows and tiles

/// A label, a load bar and a percentage, with an optional disclosure chevron.
struct UsageRow: View {
    let title: String
    let fraction: Double?
    var expanded: Binding<Bool>?

    var body: some View {
        HStack(spacing: 8) {
            if let expanded {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded.wrappedValue ? 90 : 0))
                    .frame(width: 10)
            }
            Text(title).font(.callout.weight(.medium)).frame(minWidth: 34, alignment: .leading)
            MeterBar(fraction: fraction ?? 0, tint: loadColor(fraction ?? 0))
            Text(fraction.map(Format.load) ?? "--")
                .font(.callout.weight(.semibold).monospacedDigit())
                .frame(width: 42, alignment: .trailing)
        }
        .contentShape(Rectangle())
        .onTapGesture { expanded?.wrappedValue.toggle() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(expanded == nil ? [] : .isButton)
    }
}

/// Small header-free tile with a symbol, a caption and a big value (temperatures).
struct StatTile: View {
    let symbol: String
    let caption: String
    let value: String
    var tint: Color = .primary

    var body: some View {
        VStack(spacing: 3) {
            Label(caption, systemImage: symbol)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
            Text(value)
                .font(.system(size: 20, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.panelTileFill))
    }
}

/// "Name ........ value" detail line.
struct DetailRow: View {
    let title: String
    let value: String
    var symbol: String?

    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 14) }
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value).monospacedDigit()
        }
        .font(.callout)
    }
}

/// Coloured capsule with a dot, e.g. memory pressure "Normal" / "Warning" / "Critical".
struct StatusPill: View {
    let text: String
    let tint: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(tint).frame(width: 6, height: 6)
            Text(text).font(.caption.weight(.semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Capsule().fill(tint.opacity(0.15)))
    }
}

/// A trailing menu of on/off switches for what a tab shows (its "customize" button).
struct PanelOptionsMenu<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Menu { content } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 18)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Choose what this tab shows")
    }
}

// MARK: - App icons

/// App icons for process lists (the menu bar panel, the HUD, the Activity page), cached per app.
@MainActor
enum AppIconCache {
    /// Icons are drawn once into 16 pt bitmaps (see `NSImage.bitmap(points:)`): a few KB each,
    /// so they are kept while the app runs, up to a few hundred.
    private static var icons: [String: NSImage] = [:]
    private static let executableIcon = NSWorkspace.shared.icon(for: .unixExecutable).bitmap(points: 16)

    static func icon(for bundle: URL?) -> NSImage {
        guard let bundle else { return executableIcon }
        if let cached = icons[bundle.path] { return cached }
        if icons.count >= 300 { icons.removeAll() }
        let image = NSWorkspace.shared.icon(forFile: bundle.path).bitmap(points: 16)
        icons[bundle.path] = image
        return image
    }
}
