import HUDKit
import SwiftUI

/// A ring gauge (0...1) with a big number inside. Two strokes, no blur: cheap to redraw each second.
struct RingGauge: View {
    let value: Double
    var tint: Color = .accentColor
    var lineWidth: CGFloat = 9
    var label: String
    var caption: String?

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.004, min(value, 1)))
                .stroke(tint.gradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text(label)
                    .font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit())
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                if let caption {
                    Text(caption).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(lineWidth + 4)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// Filled line chart of recent values (oldest first), drawn in one Canvas pass.
/// A second series (e.g. upload under download) can be overlaid.
struct PCSparkline: View {
    let values: [Double]
    var second: [Double]?
    var maxValue: Double?
    var tint: Color = .accentColor
    var secondTint: Color = Palette.outgoing
    var height: CGFloat = 44

    var body: some View {
        Canvas { context, size in
            let top = maxValue ?? max(values.max() ?? 0, second?.max() ?? 0, 1e-9) * 1.15
            guard top > 0 else { return }
            if let second { draw(second, top: top, tint: secondTint, in: &context, size: size) }
            draw(values, top: top, tint: tint, in: &context, size: size)
        }
        .frame(height: height)
    }

    private func draw(_ series: [Double], top: Double, tint: Color, in context: inout GraphicsContext, size: CGSize) {
        guard series.count > 1 else { return }
        // Fixed slots, newest on the right, so the line scrolls instead of stretching.
        let slots = max(series.count, 60)
        let step = size.width / CGFloat(slots - 1)
        let start = CGFloat(slots - series.count) * step
        var line = Path()
        for (i, v) in series.enumerated() {
            let y = size.height - 1 - CGFloat(min(max(v / top, 0), 1)) * (size.height - 2)
            let point = CGPoint(x: start + CGFloat(i) * step, y: y)
            if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
        }
        var area = line
        area.addLine(to: CGPoint(x: size.width, y: size.height))
        area.addLine(to: CGPoint(x: start, y: size.height))
        area.closeSubpath()
        context.fill(area, with: .linearGradient(Gradient(colors: [tint.opacity(0.28), tint.opacity(0.02)]),
                                                 startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
        context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
    }
}

/// Per-core load as a grid of small bars.
struct PCCoreGrid: View {
    let cores: [Double]

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: min(max(cores.count / 2, 4), 16))
        LazyVGrid(columns: columns, spacing: 4) {
            ForEach(Array(cores.enumerated()), id: \.offset) { _, load in
                GeometryReader { geo in
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.primary.opacity(0.07))
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(LinkFormat.loadColor(load).opacity(0.85))
                            .frame(height: max(2, geo.size.height * min(max(load, 0), 1)))
                    }
                }
                .frame(height: 26)
            }
        }
    }
}
