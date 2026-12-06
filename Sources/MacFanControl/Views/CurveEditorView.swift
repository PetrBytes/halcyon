import FanControlEngine
import SwiftUI

/// Interactive temperature (x) → fan speed % (y) graph.
///
/// - Drag a point to move it. Points can't pass their neighbours, so the curve stays in order.
/// - Double-click empty space to add a point.
/// - Right-click a point to delete it (a curve keeps at least two points).
/// - A dashed line shows the live temperature the curve is reacting to, and a dot shows the
///   speed it's currently asking for.
struct CurveEditorView: View {
    @Binding var points: [CurvePoint]
    @Binding var selection: Int?
    var liveTemperature: Double?
    var liveOutput: Double?

    /// Visible temperature range on the x axis.
    static let xRange: ClosedRange<Double> = 20...105
    private let insets = EdgeInsets(top: 12, leading: 44, bottom: 28, trailing: 14)

    var body: some View {
        GeometryReader { geo in
            let plot = CGRect(x: insets.leading, y: insets.top,
                              width: max(10, geo.size.width - insets.leading - insets.trailing),
                              height: max(10, geo.size.height - insets.top - insets.bottom))
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(nsColor: .textBackgroundColor))
                    .frame(width: plot.width, height: plot.height)
                    .offset(x: plot.minX, y: plot.minY)

                grid(in: plot)

                // Area under the curve, then the curve line itself.
                curvePath(in: plot, closed: true).fill(Color.accentColor.opacity(0.12))
                curvePath(in: plot, closed: false).stroke(Color.accentColor, lineWidth: 2)

                liveMarker(in: plot)

                ForEach(points.indices, id: \.self) { i in
                    pointHandle(i, in: plot)
                }
            }
            .contentShape(Rectangle())
            .coordinateSpace(name: "curve")
            .onTapGesture(count: 2, coordinateSpace: .named("curve")) { location in
                addPoint(at: location, in: plot)
            }
            .onTapGesture(count: 1) { selection = nil }
        }
        .frame(minHeight: 240)
    }

    // MARK: Coordinate mapping

    private func position(_ p: CurvePoint, in plot: CGRect) -> CGPoint {
        position(temperature: p.temperature, percent: p.percent, in: plot)
    }

    private func position(temperature: Double, percent: Double, in plot: CGRect) -> CGPoint {
        let r = Self.xRange
        let t = (temperature.clampedTo(r) - r.lowerBound) / (r.upperBound - r.lowerBound)
        return CGPoint(x: plot.minX + CGFloat(t) * plot.width,
                       y: plot.maxY - CGFloat(percent.clampedTo(0...100) / 100) * plot.height)
    }

    private func value(at location: CGPoint, in plot: CGRect) -> (temperature: Double, percent: Double) {
        let r = Self.xRange
        let tx = Double((location.x - plot.minX) / plot.width).clampedTo(0...1)
        let ty = Double((plot.maxY - location.y) / plot.height).clampedTo(0...1)
        return ((r.lowerBound + tx * (r.upperBound - r.lowerBound)).rounded(), (ty * 100).rounded())
    }

    // MARK: Drawing

    private func curvePath(in plot: CGRect, closed: Bool) -> Path {
        Path { path in
            guard let first = points.first, let last = points.last else { return }
            // Flat line before the first point and after the last one, matching how the curve is evaluated.
            let start = position(temperature: Self.xRange.lowerBound, percent: first.percent, in: plot)
            let end = position(temperature: Self.xRange.upperBound, percent: last.percent, in: plot)
            if closed {
                path.move(to: CGPoint(x: start.x, y: plot.maxY))
                path.addLine(to: start)
            } else {
                path.move(to: start)
            }
            for p in points { path.addLine(to: position(p, in: plot)) }
            path.addLine(to: end)
            if closed {
                path.addLine(to: CGPoint(x: end.x, y: plot.maxY))
                path.closeSubpath()
            }
        }
    }

    @ViewBuilder private func grid(in plot: CGRect) -> some View {
        let temps = stride(from: 20.0, through: 100.0, by: 10.0).map { $0 }
        let percents = stride(from: 0.0, through: 100.0, by: 20.0).map { $0 }
        Path { path in
            for t in temps {
                let x = position(temperature: t, percent: 0, in: plot).x
                path.move(to: CGPoint(x: x, y: plot.minY))
                path.addLine(to: CGPoint(x: x, y: plot.maxY))
            }
            for p in percents {
                let y = position(temperature: Self.xRange.lowerBound, percent: p, in: plot).y
                path.move(to: CGPoint(x: plot.minX, y: y))
                path.addLine(to: CGPoint(x: plot.maxX, y: y))
            }
        }
        .stroke(Color.secondary.opacity(0.2), lineWidth: 1)

        ForEach(temps, id: \.self) { t in
            Text("\(Int(t))°").font(.caption2).foregroundStyle(.secondary)
                .position(x: position(temperature: t, percent: 0, in: plot).x, y: plot.maxY + 12)
        }
        ForEach(percents, id: \.self) { p in
            Text("\(Int(p))%").font(.caption2).foregroundStyle(.secondary)
                .position(x: plot.minX - 20, y: position(temperature: Self.xRange.lowerBound, percent: p, in: plot).y)
        }
    }

    @ViewBuilder private func liveMarker(in plot: CGRect) -> some View {
        if let temp = liveTemperature {
            let x = position(temperature: temp, percent: 0, in: plot).x
            Path { path in
                path.move(to: CGPoint(x: x, y: plot.minY))
                path.addLine(to: CGPoint(x: x, y: plot.maxY))
            }
            .stroke(Color.orange, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))

            if let out = liveOutput {
                let p = position(temperature: temp, percent: out, in: plot)
                Circle().fill(Color.orange).frame(width: 10, height: 10).position(p)
                Text("\(Format.temp(temp)) · \(Format.percent(out))")
                    .font(.caption.monospacedDigit().bold())
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.orange.opacity(0.2)))
                    // Below-right of the dot, where the (rising) curve has no handles.
                    .position(x: min(max(p.x + 48, plot.minX + 50), plot.maxX - 50),
                              y: min(plot.maxY - 10, p.y + 20))
            }
        }
    }

    private func pointHandle(_ i: Int, in plot: CGRect) -> some View {
        let p = points[i]
        let pos = position(p, in: plot)
        let selected = selection == i
        return ZStack {
            Circle()
                .fill(selected ? Color.accentColor : Color(nsColor: .textBackgroundColor))
                .overlay(Circle().stroke(Color.accentColor, lineWidth: 2))
                .frame(width: 14, height: 14)
            if selected {
                Text("\(Int(p.temperature))°C · \(Int(p.percent))%")
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(.regularMaterial))
                    .fixedSize()
                    .offset(y: -20)
            }
        }
        .frame(width: 24, height: 24)   // bigger hit area than the dot
        .contentShape(Circle())
        .position(pos)
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named("curve"))
                .onChanged { drag in
                    selection = i
                    movePoint(i, to: drag.location, in: plot)
                }
        )
        .contextMenu {
            Button("Delete Point", role: .destructive) { deletePoint(i) }
                .disabled(points.count <= 2)
        }
        .help("Drag to move. Right-click to delete.")
    }

    // MARK: Editing

    private func movePoint(_ i: Int, to location: CGPoint, in plot: CGRect) {
        guard points.indices.contains(i) else { return }
        var v = value(at: location, in: plot)
        // Keep points in temperature order: at least 1 °C away from each neighbour.
        let lower = i > 0 ? points[i - 1].temperature + 1 : FanCurve.temperatureRange.lowerBound
        let upper = i < points.count - 1 ? points[i + 1].temperature - 1 : FanCurve.temperatureRange.upperBound
        if lower <= upper { v.temperature = v.temperature.clampedTo(lower...upper) }
        points[i] = CurvePoint(temperature: v.temperature, percent: v.percent)
    }

    private func addPoint(at location: CGPoint, in plot: CGRect) {
        let v = value(at: location, in: plot)
        guard !points.contains(where: { abs($0.temperature - v.temperature) < 1 }) else { return }
        let idx = points.firstIndex { $0.temperature > v.temperature } ?? points.count
        points.insert(CurvePoint(temperature: v.temperature, percent: v.percent), at: idx)
        selection = idx
    }

    private func deletePoint(_ i: Int) {
        guard points.count > 2, points.indices.contains(i) else { return }
        points.remove(at: i)
        selection = nil
    }
}
