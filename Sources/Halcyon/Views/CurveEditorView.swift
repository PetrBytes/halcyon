import AppKit
import FanControlEngine
import HUDKit
import SwiftUI

/// Interactive temperature (x) → fan speed % (y) graph.
///
/// Works like FanControl on Windows:
/// - Press on a point and drag: it moves right away. Points can't pass their neighbours.
/// - Hovering a point highlights it and shows a hand cursor.
/// - Click empty space to add a point there.
/// - Right-click a point (or select it and press Delete) to remove it; a curve keeps at least two.
/// - A dashed line shows the live temperature the curve is reacting to, and a dot shows the
///   speed it's currently asking for.
struct CurveEditorView: View {
    @Binding var points: [CurvePoint]
    @Binding var selection: Int?
    var liveTemperature: Double?
    var liveOutput: Double?

    @State private var hovered: Int?
    /// Index of the point being dragged, or -1 while a press on empty space is pending.
    @State private var dragging: Int?
    /// Points within this many pixels of the pointer count as "under" it.
    private let hitRadius: CGFloat = 12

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
            // One gesture for everything, so a press on a point starts dragging immediately
            // (separate tap + drag gestures made SwiftUI wait to tell a click from a drag).
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { drag in
                        if dragging == nil {
                            if let i = nearestPoint(to: drag.startLocation, in: plot) {
                                dragging = i
                                selection = i
                                NSCursor.closedHand.set()
                            } else {
                                dragging = -1
                            }
                        }
                        if let i = dragging, i >= 0 { movePoint(i, to: drag.location, in: plot) }
                    }
                    .onEnded { drag in
                        defer { dragging = nil; updateHover(drag.location, in: plot) }
                        guard dragging == -1 else { return }
                        // A click (not a drag) on empty space adds a point there.
                        let moved = hypot(drag.translation.width, drag.translation.height)
                        if moved < 4, plot.insetBy(dx: -4, dy: -4).contains(drag.startLocation) {
                            addPoint(at: drag.startLocation, in: plot)
                        } else {
                            selection = nil
                        }
                    }
            )
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let location): if dragging == nil { updateHover(location, in: plot) }
                case .ended:
                    if dragging == nil { hovered = nil; NSCursor.arrow.set() }
                }
            }
            .contextMenu {
                if let i = hovered ?? selection {
                    Button("Delete Point \(i + 1)", role: .destructive) { deletePoint(i) }
                        .disabled(points.count <= 2)
                }
            }
            .focusable()
            .onDeleteCommand { if let i = selection { deletePoint(i) } }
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
            .stroke(Palette.warning, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))

            if let out = liveOutput {
                let p = position(temperature: temp, percent: out, in: plot)
                Circle().fill(Palette.warning).frame(width: 10, height: 10).position(p)
                Text("\(Format.temp(temp)) · \(Format.percent(out))")
                    .font(.caption.monospacedDigit().bold())
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Palette.warning.opacity(0.2)))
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
        let active = hovered == i || dragging == i
        let size: CGFloat = active ? 18 : 14
        return ZStack {
            if active {
                Circle().fill(Color.accentColor.opacity(0.25)).frame(width: 30, height: 30)
            }
            Circle()
                .fill(selected || active ? Color.accentColor : Color(nsColor: .textBackgroundColor))
                .overlay(Circle().stroke(Color.accentColor, lineWidth: 2))
                .frame(width: size, height: size)
            if selected || active {
                Text("\(Format.temp(p.temperature)) · \(Int(p.percent))%")
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(.regularMaterial))
                    .fixedSize()
                    .offset(y: -24)
            }
        }
        .animation(.easeOut(duration: 0.12), value: active)
        .frame(width: 30, height: 30)
        .allowsHitTesting(false)   // the graph's own gesture handles points
        .position(pos)
    }

    private func nearestPoint(to location: CGPoint, in plot: CGRect) -> Int? {
        var best: (i: Int, d: CGFloat)?
        for i in points.indices {
            let q = position(points[i], in: plot)
            let d = hypot(q.x - location.x, q.y - location.y)
            if d <= hitRadius, d < (best?.d ?? .infinity) { best = (i, d) }
        }
        return best?.i
    }

    private func updateHover(_ location: CGPoint, in plot: CGRect) {
        let h = nearestPoint(to: location, in: plot)
        if h != hovered { hovered = h }
        (h == nil ? (plot.contains(location) ? NSCursor.crosshair : NSCursor.arrow) : NSCursor.openHand).set()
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
