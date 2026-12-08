import SwiftUI

// Building blocks for the larger system widgets (disk, network, power, displays): a line
// chart with a labelled scale, big rate tiles, label/value rows and small section titles.
// All static drawing: nothing here animates, so a refresh costs one redraw.

/// One line in a `HUDLineChart`.
public struct HUDSeries {
    public let values: [Double]
    public let tint: Color

    public init(_ values: [Double], tint: Color) {
        self.values = values
        self.tint = tint
    }
}

/// Rounds a chart's top up to a round number (1, 2 or 5 times a power of ten), so the scale
/// label reads "500 KB/s" instead of "437 KB/s".
public enum HUDScale {
    public static func nice(_ value: Double, floor minimum: Double = 1) -> Double {
        let v = Swift.max(value, minimum)
        let magnitude = pow(10, (log10(v)).rounded(.down))
        for step in [1.0, 2, 5, 10] where step * magnitude >= v { return step * magnitude }
        return 10 * magnitude
    }
}

/// Several lines over one scale, newest on the right, with a dashed top line labelled with
/// the scale ("500 KB/s", "100%"). One Canvas pass.
public struct HUDLineChart: View {
    private let series: [HUDSeries]
    private let maxValue: Double
    private let scale: String?
    private let capacity: Int?
    private let height: CGFloat
    @Environment(\.hudAppearance) private var appearance

    /// `capacity`: how many points fill the width, so a history that is still filling up grows
    /// from the right instead of stretching. Nil stretches the values over the width.
    public init(_ series: [HUDSeries], max maxValue: Double, scale: String? = nil,
                capacity: Int? = nil, height: CGFloat = 40) {
        self.series = series
        self.maxValue = maxValue
        self.scale = scale
        self.capacity = capacity
        self.height = height
    }

    public var body: some View {
        Canvas { context, size in
            let top: CGFloat = scale == nil ? 1 : 12
            let plot = CGRect(x: 0, y: top, width: size.width, height: size.height - top - 1)
            var dash = Path()
            dash.move(to: CGPoint(x: 0, y: plot.minY))
            dash.addLine(to: CGPoint(x: size.width, y: plot.minY))
            context.stroke(dash, with: .color(.primary.opacity(0.22)),
                           style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            var base = Path()
            base.move(to: CGPoint(x: 0, y: plot.maxY))
            base.addLine(to: CGPoint(x: size.width, y: plot.maxY))
            context.stroke(base, with: .color(.primary.opacity(0.10)), lineWidth: 1)
            if let scale {
                context.draw(Text(scale).font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary),
                             at: CGPoint(x: 0, y: 0), anchor: .topLeading)
            }
            guard maxValue > 0 else { return }
            for (index, line) in series.enumerated() where line.values.count > 1 {
                let slots = Swift.max(capacity ?? line.values.count, line.values.count)
                let step = plot.width / CGFloat(slots - 1)
                let start = CGFloat(slots - line.values.count) * step
                var path = Path()
                for (i, v) in line.values.enumerated() {
                    let fraction = CGFloat(Swift.min(Swift.max(v / maxValue, 0), 1))
                    let point = CGPoint(x: start + CGFloat(i) * step, y: plot.maxY - fraction * plot.height)
                    if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                if index == 0 {
                    // Only the first line gets the soft fill, so overlapping lines stay readable.
                    var area = path
                    area.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
                    area.addLine(to: CGPoint(x: start, y: plot.maxY))
                    area.closeSubpath()
                    context.fill(area, with: .linearGradient(
                        Gradient(colors: [line.tint.opacity(0.30), line.tint.opacity(0)]),
                        startPoint: CGPoint(x: 0, y: plot.minY), endPoint: CGPoint(x: 0, y: plot.maxY)))
                }
                context.stroke(path, with: .color(line.tint), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// A big number with an arrow and a caption: "↓ 298 KB/s, Read".
public struct HUDRateTile: View {
    private let symbol: String
    private let value: String
    private let caption: String
    private let tint: Color

    public init(_ symbol: String, _ value: String, caption: String, tint: Color) {
        self.symbol = symbol
        self.value = value
        self.caption = caption
        self.tint = tint
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).font(.system(size: 12, weight: .bold)).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 0) {
                Text(value).font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(caption).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A label on the left and a value on the right, with an optional icon and a second line.
public struct HUDRow: View {
    private let label: String
    private let value: String
    private let caption: String?
    private let symbol: String?
    private let tint: Color?

    public init(_ label: String, _ value: String, caption: String? = nil, symbol: String? = nil, tint: Color? = nil) {
        self.label = label
        self.value = value
        self.caption = caption
        self.symbol = symbol
        self.tint = tint
    }

    public var body: some View {
        HStack(alignment: caption == nil ? .firstTextBaseline : .center, spacing: 6) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(tint ?? .secondary).frame(width: 15)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(label).foregroundStyle(symbol == nil ? .secondary : .primary).lineLimit(1)
                if let caption { Text(caption).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 6)
            Text(value).fontWeight(.semibold).monospacedDigit().lineLimit(1)
                .foregroundStyle(symbol == nil ? (tint ?? .primary) : .primary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A small grey heading inside a card ("Live activity", "Drive health").
public struct HUDSectionTitle: View {
    private let title: String

    public init(_ title: String) { self.title = title }

    public var body: some View {
        Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 3)
    }
}

/// A thin line between a card's sections.
public struct HUDDivider: View {
    public init() {}

    public var body: some View {
        Rectangle().fill(Color.primary.opacity(0.10)).frame(height: 1).padding(.vertical, 1)
    }
}

/// A small rounded tag: "APFS", "Internal", a memory pressure dot.
public struct HUDBadge: View {
    private let text: String
    private let tint: Color?
    private let dot: Bool

    public init(_ text: String, tint: Color? = nil, dot: Bool = false) {
        self.text = text
        self.tint = tint
        self.dot = dot
    }

    public var body: some View {
        HStack(spacing: 4) {
            if dot, let tint { Circle().fill(tint).frame(width: 6, height: 6) }
            Text(text).font(.system(size: 10, weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(dot ? AnyShapeStyle(.primary) : AnyShapeStyle(tint ?? Color.secondary))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background((tint ?? .primary).opacity(dot ? 0.18 : 0.10), in: Capsule())
    }
}
