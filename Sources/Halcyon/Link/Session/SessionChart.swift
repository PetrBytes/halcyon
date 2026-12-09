import AppKit
import SwiftUI

/// One line of a chart.
struct ChartSeries: Identifiable {
    let id: String
    let name: String
    let values: [Double]
    let tint: Color
    var dashed = false
}

/// A chart for the device pages: several lines on one scale, each one switched on and off by
/// its chip, a dashed line at the top of the scale with its value written on it, and a readout
/// under the pointer. The newest value is on the right; fixed slots, so lines scroll in.
///
/// Nothing animates. It draws when a value changes or the pointer moves over it.
struct SessionChart: View {
    let series: [ChartSeries]
    /// A fixed top, such as 1 for fractions. Otherwise the scale rounds up from the highest value.
    var maxValue: Double?
    let slots: Int
    /// Seconds between two values.
    let step: Double
    let format: (Double) -> String
    let palette: SessionPalette
    /// Fill under the first line.
    var fill = true
    /// Chips that hide and show each line (off when the page has its own picker).
    var showChips = true

    @State private var hidden: Set<String> = []
    @State private var hoverX: CGFloat?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showChips && series.count > 1 { chips }
            GeometryReader { geo in
                let shown = series.filter { !hidden.contains($0.id) }
                let top = maxValue ?? Self.niceTop(shown.compactMap { $0.values.suffix(slots).max() }.max() ?? 0)
                ZStack(alignment: .topLeading) {
                    Canvas { context, size in
                        draw(shown, top: top, in: &context, size: size)
                    }
                    Text(format(top))
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(palette.muted)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Color.black.opacity(0.35)))
                        .offset(x: 4, y: 3)
                        .allowsHitTesting(false)
                    if let hoverX, geo.size.width > 0 {
                        readout(shown, x: hoverX, size: geo.size)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(point): hoverX = min(max(point.x, 0), geo.size.width)
                    case .ended: hoverX = nil
                    }
                }
            }
            HStack {
                Text(Self.span(Double(max(slots - 1, 1)) * step))
                Spacer()
                Text("Now")
            }
            .font(.system(size: 10.5))
            .foregroundStyle(palette.muted.opacity(0.8))
        }
    }

    // MARK: Chips

    private var chips: some View {
        HStack(spacing: 6) {
            ForEach(series) { s in
                let off = hidden.contains(s.id)
                Button {
                    if off {
                        hidden.remove(s.id)
                    } else if hidden.count < series.count - 1 {
                        hidden.insert(s.id)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(off ? Color.clear : s.tint).frame(width: 8, height: 8)
                            .overlay(Circle().strokeBorder(s.tint, lineWidth: 1.5))
                        Text(s.name).font(.system(size: 11.5, weight: .medium))
                        if let last = s.values.last {
                            Text(format(last)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(palette.muted)
                        }
                    }
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(off ? 0.03 : 0.08)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.08)))
                    .opacity(off ? 0.55 : 1)
                }
                .buttonStyle(.plain)
                .help(off ? "Show \(s.name)" : "Hide \(s.name)")
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Drawing

    private func draw(_ shown: [ChartSeries], top: Double, in context: inout GraphicsContext, size: CGSize) {
        guard top > 0, size.width > 2, size.height > 2 else { return }
        for f in [0.25, 0.5, 0.75] {
            let y = size.height * f
            context.stroke(Path { p in p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)) },
                           with: .color(.white.opacity(0.045)), lineWidth: 1)
        }
        // The top of the scale, dashed.
        context.stroke(Path { p in p.move(to: CGPoint(x: 0, y: 0.5)); p.addLine(to: CGPoint(x: size.width, y: 0.5)) },
                       with: .color(.white.opacity(0.22)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        context.stroke(Path { p in
            p.move(to: CGPoint(x: 0, y: size.height - 0.5)); p.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
        }, with: .color(.white.opacity(0.1)), lineWidth: 1)
        for (n, s) in shown.enumerated().reversed() {
            let values = Array(s.values.suffix(slots))
            guard values.count > 1 else { continue }
            let count = max(values.count, slots)
            let stepX = size.width / CGFloat(count - 1)
            let start = CGFloat(count - values.count) * stepX
            var line = Path()
            for (i, v) in values.enumerated() {
                let point = CGPoint(x: start + CGFloat(i) * stepX, y: y(v, top: top, height: size.height))
                if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            if fill, n == 0, !s.dashed {
                var area = line
                area.addLine(to: CGPoint(x: size.width, y: size.height))
                area.addLine(to: CGPoint(x: start, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .linearGradient(Gradient(colors: [s.tint.opacity(0.30), s.tint.opacity(0)]),
                                                         startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            }
            context.stroke(line, with: .color(s.tint),
                           style: StrokeStyle(lineWidth: n == 0 ? 2 : 1.6, lineCap: .round, lineJoin: .round,
                                              dash: s.dashed ? [5, 4] : []))
        }
    }

    private func y(_ v: Double, top: Double, height: CGFloat) -> CGFloat {
        height - 1 - CGFloat(min(max(v / top, 0), 1)) * (height - 2)
    }

    // MARK: Readout

    @ViewBuilder private func readout(_ shown: [ChartSeries], x: CGFloat, size: CGSize) -> some View {
        let longest = max(shown.map { min($0.values.count, slots) }.max() ?? 0, slots)
        let slot = Int((x / max(size.width, 1) * CGFloat(longest - 1)).rounded())
        let ago = Double(longest - 1 - slot) * step
        let rows: [(String, Color, Double)] = shown.compactMap { s in
            let values = Array(s.values.suffix(slots))
            let i = slot - (longest - values.count)
            guard values.indices.contains(i) else { return nil }
            return (s.name, s.tint, values[i])
        }
        let snapped = CGFloat(slot) * size.width / CGFloat(max(longest - 1, 1))
        Rectangle().fill(Color.white.opacity(0.35)).frame(width: 1, height: size.height)
            .offset(x: snapped)
            .allowsHitTesting(false)
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(ago < 0.5 ? "Now" : "\(Self.span(ago)) ago")
                    .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(palette.muted)
                ForEach(rows, id: \.0) { row in
                    HStack(spacing: 6) {
                        Circle().fill(row.1).frame(width: 7, height: 7)
                        Text(row.0).font(.system(size: 11.5))
                        Spacer(minLength: 8)
                        Text(format(row.2)).font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    }
                }
            }
            .padding(8)
            .frame(width: 168)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.black.opacity(0.72)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
            .offset(x: snapped + 186 > size.width ? snapped - 178 : snapped + 10, y: 22)
            .allowsHitTesting(false)
        }
    }

    // MARK: Scale

    /// Rounds up to 1, 2 or 5 times a power of ten, so the dashed line reads cleanly.
    static func niceTop(_ value: Double) -> Double {
        guard value > 0, value.isFinite else { return 1 }
        let exponent = floor(log10(value))
        let base = pow(10, exponent)
        for m in [1.0, 2.0, 2.5, 5.0, 10.0] where value <= m * base { return m * base }
        return 10 * base
    }

    static func span(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s < 90 { return "\(s) s" }
        if s % 60 == 0 || s < 600 { return "\(Int((Double(s) / 60).rounded())) min" }
        return "\(s / 60) min"
    }
}

/// Readings of temperature and fan sensors.
enum SensorFormat {
    static func value(_ v: Double, fan: Bool) -> String {
        fan ? String(format: "%.0f rpm", v) : Format.temp(v)
    }
}

/// A small line for lists, no axes.
struct SessionSparkline: View {
    let values: [Double]
    var maxValue: Double?
    let tint: Color
    var slots = 60

    var body: some View {
        Canvas { context, size in
            let series = Array(values.suffix(slots))
            guard series.count > 1, size.width > 2 else { return }
            let lowest = maxValue == nil ? (series.min() ?? 0) : 0
            let top = maxValue ?? max((series.max() ?? 0), lowest + 1e-9)
            let range = max(top - lowest, 1e-9)
            let count = max(series.count, slots)
            let step = size.width / CGFloat(count - 1)
            let start = CGFloat(count - series.count) * step
            var line = Path()
            for (i, v) in series.enumerated() {
                let y = size.height - 1 - CGFloat(min(max((v - lowest) / range, 0), 1)) * (size.height - 2)
                let p = CGPoint(x: start + CGFloat(i) * step, y: y)
                if i == 0 { line.move(to: p) } else { line.addLine(to: p) }
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: start, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .color(tint.opacity(0.16)))
            context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
        }
    }
}
