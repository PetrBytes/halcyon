import HalcyonLink
import SystemMetrics
import SwiftUI

/// A line the power graphs can draw: the whole system, or one part of it. Which ones show is
/// the person's choice, kept in `PCSessionSettings.powerSeries`.
enum PowerSeries: String, CaseIterable, Identifiable {
    case total, cpu, gpu, mem, disk, fan, board, psu, rest

    var id: String { rawValue }

    var title: String {
        switch self {
        case .total: return "Total"
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .mem: return "Memory"
        case .disk: return "Drives"
        case .fan: return "Fans"
        case .board: return "Board"
        case .psu: return "Supply loss"
        case .rest: return "Everything else"
        }
    }

    func tint(_ p: SessionPalette) -> Color {
        switch self {
        case .total: return p.warm
        case .cpu: return p.primary
        case .gpu: return p.secondary
        case .mem: return p.tertiary
        case .disk: return p.cool
        case .fan: return Color(p3: 0x7FD8FF)
        case .board: return Color(p3: 0xC7F25A)
        case .psu: return Color(p3: 0xFF5FA2)
        case .rest: return p.muted
        }
    }

    /// Its history: the PC's breakdown when it sends one, else the readings older versions send.
    func history(_ h: PCHistory) -> MetricHistory? {
        switch self {
        case .total: return h.power
        case .cpu: return h.powerParts["cpu"] ?? (h.cpuPower.isEmpty ? nil : h.cpuPower)
        case .gpu: return h.powerParts["gpu"] ?? (h.gpuPower.isEmpty ? nil : h.gpuPower)
        default: return h.powerParts[rawValue]
        }
    }

    /// The lines this PC can draw, in a fixed order.
    static func available(_ h: PCHistory) -> [PowerSeries] {
        allCases.filter { ($0.history(h)?.count ?? 0) > 0 }
    }
}

enum PowerFormat {
    static func watts(_ w: Double) -> String { String(format: w < 10 ? "%.1f W" : "%.0f W", w) }

    static func energy(_ wh: Double) -> (String, String) {
        if wh >= 1000 { return (String(format: wh >= 10_000 ? "%.1f" : "%.2f", wh / 1000), "kWh") }
        return (String(format: wh < 10 ? "%.1f" : "%.0f", wh), "Wh")
    }

    /// "9:02 AM" today, "Tue 10:00 PM" before.
    static func time(_ e: PCEnergy) -> String {
        let date = Date(timeIntervalSince1970: e.since)
        return Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    /// "Since the PC started at 9:02 AM", "Since the PC woke at 1:15 PM"...
    static func since(_ e: PCEnergy) -> String {
        let time = time(e)
        switch e.from {
        case "boot": return "Since the PC started at \(time)"
        case "wake": return "Since the PC woke at \(time)"
        default: return "Since Halcyon Link started at \(time)"
        }
    }

    static func sinceShort(_ e: PCEnergy) -> String {
        switch e.from {
        case "boot": return "Since startup"
        case "wake": return "Since waking"
        default: return "Since Link started"
        }
    }

    static func source(_ power: PCPower?, _ s: PCStats?) -> String {
        switch power?.src {
        case "psu": return "The whole system, read by its power supply"
        case "battery": return "The whole system, from its battery"
        case "psys": return "The whole system, from the PC's own power meter"
        case "parts": return "Every part added up. Parts marked “est.” are estimates from typical figures."
        default: return s?.sysPower != nil ? "The whole system, from its power supply or battery" : "Processor and graphics card"
        }
    }

    /// The short version for the sidebar and the tile.
    static func short(_ power: PCPower?, _ s: PCStats?) -> String? {
        if let power { return power.isEstimate ? "Whole system, est." : "Whole system" }
        if s?.sysPower != nil { return "Whole system" }
        return s?.totalPower != nil ? "CPU + GPU" : nil
    }
}

/// A small "est." mark beside a figure that is an estimate.
struct EstimateMark: View {
    let palette: SessionPalette

    var body: some View {
        Text("est.")
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(palette.muted)
            .padding(.horizontal, 5).padding(.vertical, 1.5)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .help("An estimate from typical figures for this kind of part, not a reading")
    }
}

/// Toggles for the power graph's lines; the choice is saved with the session's settings.
struct PowerSeriesPicker: View {
    let available: [PowerSeries]
    let palette: SessionPalette
    let latest: (PowerSeries) -> Double?
    private var store: PCSessionStore { .shared }

    var body: some View {
        let chosen = Set(store.settings.powerSeries)
        FlowRow(spacing: 6) {
            ForEach(available) { series in
                let on = chosen.contains(series.rawValue)
                Button { toggle(series, on: on, chosen: chosen) } label: {
                    HStack(spacing: 6) {
                        Circle().fill(on ? series.tint(palette) : Color.clear).frame(width: 8, height: 8)
                            .overlay(Circle().strokeBorder(series.tint(palette), lineWidth: 1.5))
                        Text(series.title).font(.system(size: 11.5, weight: .medium))
                        if let w = latest(series) {
                            Text(PowerFormat.watts(w)).font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(palette.muted)
                        }
                    }
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(on ? 0.08 : 0.03)))
                    .overlay(Capsule().strokeBorder(on ? series.tint(palette).opacity(0.5) : Color.white.opacity(0.08)))
                    .opacity(on ? 1 : 0.6)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help(on ? "Take \(series.title) off the graph" : "Add \(series.title) to the graph")
            }
        }
    }

    private func toggle(_ series: PowerSeries, on: Bool, chosen: Set<String>) {
        var next = store.settings.powerSeries
        if on {
            // At least one line stays.
            guard chosen.intersection(available.map(\.rawValue)).count > 1 else { return }
            next.removeAll { $0 == series.rawValue }
        } else {
            next.append(series.rawValue)
        }
        store.settings.powerSeries = next
    }
}

/// Several lines on one scale, for a tile: the chosen power series. The first fills under it.
struct SessionMultiGraph: View {
    struct Line {
        let values: [Double]
        let tint: Color
    }

    let lines: [Line]
    let slots: Int

    var body: some View {
        Canvas { context, size in
            let top = (lines.compactMap { $0.values.suffix(slots).max() }.max() ?? 0) * 1.18
            guard top > 0, size.width > 2, size.height > 2 else { return }
            for f in [0.25, 0.5, 0.75] {
                let y = size.height * f
                context.stroke(Path { p in p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)) },
                               with: .color(.white.opacity(0.045)), lineWidth: 1)
            }
            for (n, line) in lines.enumerated().reversed() {
                let series = Array(line.values.suffix(slots))
                guard series.count > 1 else { continue }
                let count = max(series.count, slots)
                let step = size.width / CGFloat(count - 1)
                let start = CGFloat(count - series.count) * step
                var path = Path()
                for (i, v) in series.enumerated() {
                    let y = size.height - 1 - CGFloat(min(max(v / top, 0), 1)) * (size.height - 2)
                    let point = CGPoint(x: start + CGFloat(i) * step, y: y)
                    if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                if n == 0 {
                    var area = path
                    area.addLine(to: CGPoint(x: size.width, y: size.height))
                    area.addLine(to: CGPoint(x: start, y: size.height))
                    area.closeSubpath()
                    context.fill(area, with: .linearGradient(Gradient(colors: [line.tint.opacity(0.28), line.tint.opacity(0)]),
                                                             startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                }
                context.stroke(path, with: .color(line.tint),
                               style: StrokeStyle(lineWidth: n == 0 ? 2 : 1.6, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

/// Where the power goes: one bar split by part, then a row per part with its share.
struct PowerBreakdownView: View {
    let power: PCPower
    let history: PCHistory
    let palette: SessionPalette
    let slots: Int

    var body: some View {
        let parts = power.parts.sorted { $0.w > $1.w }
        let total = max(power.total, parts.reduce(0) { $0 + $1.w }, 1e-9)
        VStack(alignment: .leading, spacing: 12) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(parts) { part in
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(tint(part).opacity(part.isEstimate ? 0.7 : 1))
                            .frame(width: max(2, (geo.size.width - CGFloat(parts.count) * 2) * part.w / total))
                            .help("\(part.n): \(PowerFormat.watts(part.w))")
                    }
                }
            }
            .frame(height: 16)
            VStack(spacing: 0) {
                ForEach(parts) { part in
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 3).fill(tint(part)).frame(width: 10, height: 10)
                        Text(part.n).lineLimit(1)
                        if part.isEstimate { EstimateMark(palette: palette) }
                        Spacer(minLength: 8)
                        if let h = PowerSeries(rawValue: part.k)?.history(history) {
                            SessionSparkline(values: h.values, tint: tint(part), slots: slots).frame(width: 110, height: 18)
                        }
                        Text(String(format: "%.0f%%", part.w / total * 100))
                            .foregroundStyle(palette.muted).frame(width: 44, alignment: .trailing)
                        Text(PowerFormat.watts(part.w))
                            .font(.system(size: 13.5, weight: .semibold, design: .rounded).monospacedDigit())
                            .frame(width: 64, alignment: .trailing)
                    }
                    .font(.system(size: 13).monospacedDigit())
                    .frame(height: 30)
                    .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1) }
                }
            }
        }
    }

    private func tint(_ part: PCPower.Part) -> Color {
        (PowerSeries(rawValue: part.k) ?? .rest).tint(palette)
    }
}

