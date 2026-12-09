import AppKit
import HalcyonLink
import SystemMetrics
import SwiftUI

/// One tile of the session. Every tile reads `LinkSession.shared` directly, so a tile only
/// redraws when a value it shows changes.
struct SessionTileView: View {
    let kind: PCSessionSettings.TileKind
    let size: PCSessionSettings.TileSize
    let palette: SessionPalette
    let settings: PCSessionSettings

    var body: some View {
        tile.modifier(TileOpens(page: kind.page, palette: palette))
    }

    @ViewBuilder private var tile: some View {
        let ctx = TileContext(size: size, palette: palette, settings: settings)
        switch kind {
        case .cpu: CPUTile(ctx: ctx)
        case .gpu: GPUTile(ctx: ctx)
        case .power: PowerTile(ctx: ctx)
        case .memory: MemoryTile(ctx: ctx)
        case .network: NetworkTile(ctx: ctx)
        case .disks: DisksTile(ctx: ctx)
        case .temps: TempsTile(ctx: ctx)
        case .cores: CoresTile(ctx: ctx)
        case .processes: ProcessesTile(ctx: ctx)
        case .game: GameTile(ctx: ctx)
        case .claude: ClaudeTile(ctx: ctx)
        case .system: SystemTile(ctx: ctx)
        case .battery: BatteryTile(ctx: ctx)
        case .clock: ClockTile(ctx: ctx)
        }
    }
}

/// A tile opens its device's page when clicked; it lights up under the pointer to say so.
/// Buttons and menus inside a tile still get their own clicks.
struct TileOpens: ViewModifier {
    let page: SessionPage
    let palette: SessionPalette
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(palette.primary.opacity(hovering ? 0.55 : 0), lineWidth: 1.5)
                    .allowsHitTesting(false)
            )
            .overlay(alignment: .bottomTrailing) {
                if hovering {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(palette.primary)
                        .padding(12)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .onTapGesture { PCSessionStore.shared.open(page) }
            .onHover { hovering = $0 }
            .help("Open \(page.title)")
            .accessibilityAddTraits(.isButton)
    }
}

struct TileContext {
    let size: PCSessionSettings.TileSize
    let palette: SessionPalette
    let settings: PCSessionSettings

    var isBig: Bool { size == .large }
    var isWide: Bool { size == .wide || size == .large }
    var bigNumber: CGFloat { size == .large ? 64 : (size == .small ? 38 : 46) }
    var link: LinkSession { .shared }

    /// The part of a history the graphs show.
    func recent(_ h: MetricHistory) -> [Double] {
        Array(h.values.suffix(slots))
    }

    var slots: Int { max(20, settings.graphSeconds / max(settings.every, 1)) }
}

// MARK: - Chrome

struct SessionCard<Content: View>: View {
    let title: String
    let symbol: String
    let tint: Color
    var trailing: String?
    let palette: SessionPalette
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(tint)
                Text(title.uppercased())
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(1.1)
                    .foregroundStyle(palette.muted)
                Spacer(minLength: 6)
                if let trailing {
                    Text(trailing).font(.system(size: 11.5)).foregroundStyle(palette.muted.opacity(0.85)).lineLimit(1)
                }
            }
            // minHeight 0: content taller than the tile is cut at its bottom edge. Without it the
            // card grew past its cell and, centred there, overlapped the tiles above and below.
            content()
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(16)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LinearGradient(colors: [Color.white.opacity(0.075), Color.white.opacity(0.035)],
                                     startPoint: .top, endPoint: .bottom))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(LinearGradient(colors: [Color.white.opacity(0.14), Color.white.opacity(0.04)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// A big reading with its unit, e.g. "42" "%".
struct BigReading: View {
    let value: String
    var unit: String?
    let size: CGFloat
    var tint: Color = .primary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value)
                .font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(tint)
                .contentTransition(.numericText())
            if let unit {
                Text(unit).font(.system(size: size * 0.38, weight: .medium, design: .rounded)).opacity(0.7)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.5)
    }
}

/// Small label over a value, for the detail rows of a tile.
struct TileStat: View {
    let label: String
    let value: String
    let palette: SessionPalette
    var tint: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 10.5, weight: .medium)).foregroundStyle(palette.muted).lineLimit(1)
            Text(value).font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(tint ?? palette.text).lineLimit(1).minimumScaleFactor(0.7)
        }
    }
}

/// A filled line graph that takes all the room it's given, newest on the right. Fixed slots,
/// so the line scrolls in from the right instead of stretching.
struct SessionGraph: View {
    let values: [Double]
    var second: [Double]?
    var maxValue: Double?
    let tint: Color
    var secondTint: Color = .clear
    let slots: Int

    var body: some View {
        Canvas { context, size in
            let top = maxValue ?? max(values.max() ?? 0, second?.max() ?? 0, 1e-9) * 1.18
            guard top > 0, size.width > 2, size.height > 2 else { return }
            // Faint guide lines at a quarter, half and three quarters.
            for f in [0.25, 0.5, 0.75] {
                let y = size.height * f
                context.stroke(Path { p in p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)) },
                               with: .color(.white.opacity(0.045)), lineWidth: 1)
            }
            if let second { draw(second, top: top, tint: secondTint, in: &context, size: size) }
            draw(values, top: top, tint: tint, in: &context, size: size)
        }
    }

    private func draw(_ series: [Double], top: Double, tint: Color, in context: inout GraphicsContext, size: CGSize) {
        guard series.count > 1 else { return }
        let count = max(series.count, slots)
        let step = size.width / CGFloat(count - 1)
        let start = CGFloat(count - series.count) * step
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
        context.fill(area, with: .linearGradient(Gradient(colors: [tint.opacity(0.32), tint.opacity(0.0)]),
                                                 startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
        context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        if let last = series.last {
            let y = size.height - 1 - CGFloat(min(max(last / top, 0), 1)) * (size.height - 2)
            context.fill(Path(ellipseIn: CGRect(x: size.width - 4, y: y - 3, width: 6, height: 6)), with: .color(tint))
        }
    }
}

/// Thin bar for a fraction 0...1.
struct SessionBar: View {
    let fraction: Double
    let tint: Color
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule().fill(LinearGradient(colors: [tint.opacity(0.75), tint], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(height, geo.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: height)
    }
}

/// Ring gauge in the session's colours.
struct SessionRing: View {
    let value: Double
    let tint: Color
    let label: String
    var lineWidth: CGFloat = 10

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.08), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.004, min(value, 1)))
                .stroke(AngularGradient(colors: [tint.opacity(0.55), tint], center: .center),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: tint.opacity(0.45), radius: 6)
            Text(label)
                .font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .padding(lineWidth + 6)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

private func percentNumber(_ f: Double?) -> String {
    guard let f else { return "--" }
    return String(format: "%.0f", f * 100)
}

private func unavailable(_ text: String, _ palette: SessionPalette) -> some View {
    Text(text).font(.system(size: 13)).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
}

// MARK: - CPU and GPU

private struct CPUTile: View {
    let ctx: TileContext

    var body: some View {
        let s = ctx.link.stats
        let p = ctx.palette
        SessionCard(title: "CPU", symbol: "cpu", tint: p.primary, trailing: ctx.link.info?.cpu, palette: p) {
            UsageBody(ctx: ctx, value: s?.cpu, tint: p.primary, history: ctx.link.history.cpu,
                      details: [("Clock", LinkFormat.clock(s?.cpuMHz)),
                                ("Temp", s?.cpuTemp.map { Format.temp($0) }),
                                ("Power", LinkFormat.watts(s?.cpuPower)),
                                ("Threads", ctx.link.info?.cores.map { "\($0)" })])
        }
    }
}

private struct GPUTile: View {
    let ctx: TileContext

    var body: some View {
        let s = ctx.link.stats
        let p = ctx.palette
        let vram: String? = {
            guard let used = s?.vramUsed, let total = s?.vramTotal ?? ctx.link.info?.vram, total > 0 else { return nil }
            return "\(LinkFormat.bytes(used)) / \(LinkFormat.bytes(total))"
        }()
        SessionCard(title: "GPU", symbol: "rectangle.3.group", tint: p.secondary, trailing: ctx.link.info?.gpu, palette: p) {
            UsageBody(ctx: ctx, value: s?.gpu, tint: p.secondary, history: ctx.link.history.gpu,
                      details: [("Temp", s?.gpuTemp.map { Format.temp($0) }),
                                ("Power", LinkFormat.watts(s?.gpuPower)),
                                ("VRAM", vram),
                                ("Clock", LinkFormat.clock(s?.gpuMHz)),
                                ("Fan", s?.gpuFan.map { String(format: "%.0f%%", $0 * 100) })])
        }
    }
}

/// Big percentage, details and a graph, laid out for the tile's size.
private struct UsageBody: View {
    let ctx: TileContext
    let value: Double?
    let tint: Color
    let history: MetricHistory
    let details: [(String, String?)]

    var body: some View {
        let shown = details.compactMap { d in d.1.map { (d.0, $0) } }
        let graph = SessionGraph(values: ctx.recent(history), maxValue: 1, tint: tint, slots: ctx.slots)
        if ctx.isWide {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    BigReading(value: percentNumber(value), unit: "%", size: ctx.bigNumber)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 78), alignment: .leading)], alignment: .leading, spacing: 8) {
                        ForEach(shown.prefix(ctx.isBig ? 6 : 4), id: \.0) { TileStat(label: $0.0, value: $0.1, palette: ctx.palette) }
                    }
                }
                .frame(width: ctx.isBig ? 230 : 190, alignment: .leading)
                graph
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    BigReading(value: percentNumber(value), unit: "%", size: ctx.bigNumber)
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 2) {
                        ForEach(shown.prefix(2), id: \.0) { d in
                            Text(d.1).font(.system(size: 12.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(ctx.palette.muted)
                        }
                    }
                }
                graph
                if ctx.size == .tall {
                    ForEach(shown.dropFirst(2), id: \.0) { d in
                        HStack {
                            Text(d.0).foregroundStyle(ctx.palette.muted)
                            Spacer()
                            Text(d.1).monospacedDigit()
                        }
                        .font(.system(size: 13))
                    }
                }
            }
        }
    }
}

// MARK: - Power

private struct PowerTile: View {
    let ctx: TileContext

    var body: some View {
        let s = ctx.link.stats
        let p = ctx.palette
        let h = ctx.link.history
        let chosen = PowerSeries.available(h).filter { ctx.settings.powerSeries.contains($0.rawValue) }
        SessionCard(title: "Power draw", symbol: "bolt.fill", tint: p.warm,
                    trailing: PowerFormat.short(s?.power, s), palette: p) {
            if let total = s?.totalPower {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        BigReading(value: String(format: "%.0f", total), unit: "W", size: ctx.bigNumber)
                        if s?.power?.isEstimate == true { EstimateMark(palette: p) }
                        Spacer(minLength: 4)
                        if let e = s?.energy {
                            let energy = PowerFormat.energy(e.wh)
                            Text("\(energy.0) \(energy.1)").font(.system(size: 12.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(p.muted)
                                .help(PowerFormat.since(e))
                        }
                    }
                    HStack(spacing: 16) {
                        ForEach(chosen.filter { $0 != .total }.prefix(ctx.isWide ? 5 : 3)) { series in
                            if let w = series.history(h)?.last {
                                TileStat(label: series.title, value: PowerFormat.watts(w), palette: p, tint: series.tint(p))
                            }
                        }
                        if let r = s?.batteryRate, s?.onAC == false {
                            TileStat(label: "Battery", value: String(format: "%.0f W", abs(r)), palette: p)
                        }
                    }
                    SessionMultiGraph(lines: (chosen.isEmpty ? [.total] : chosen).compactMap { series in
                        series.history(h).map { SessionMultiGraph.Line(values: $0.values, tint: series.tint(p)) }
                    }, slots: ctx.slots)
                    .frame(minHeight: 0)
                }
            } else {
                unavailable("This PC doesn't report its power draw. NVIDIA graphics cards and most Intel and AMD laptops do.", p)
            }
        }
    }
}

// MARK: - Memory

private struct MemoryTile: View {
    let ctx: TileContext

    var body: some View {
        let s = ctx.link.stats
        let p = ctx.palette
        let total = s?.ramTotal ?? ctx.link.info?.ram
        let fraction: Double? = {
            guard let used = s?.ramUsed, let total, total > 0 else { return nil }
            return Double(used) / Double(total)
        }()
        SessionCard(title: "Memory", symbol: "memorychip", tint: p.tertiary,
                    trailing: total.map { LinkFormat.bytes($0) }, palette: p) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    BigReading(value: percentNumber(fraction), unit: "%", size: ctx.bigNumber)
                    Spacer(minLength: 4)
                    if let used = s?.ramUsed {
                        Text("\(LinkFormat.bytes(used)) used").font(.system(size: 12.5).monospacedDigit())
                            .foregroundStyle(p.muted)
                    }
                }
                SessionGraph(values: ctx.recent(ctx.link.history.memory), maxValue: 1, tint: p.tertiary, slots: ctx.slots)
                if let used = s?.vramUsed, let vt = s?.vramTotal ?? ctx.link.info?.vram, vt > 0, ctx.size != .small {
                    HStack {
                        Text("Graphics memory").foregroundStyle(p.muted)
                        Spacer()
                        Text("\(LinkFormat.bytes(used)) / \(LinkFormat.bytes(vt))").monospacedDigit()
                    }
                    .font(.system(size: 12.5))
                    SessionBar(fraction: Double(used) / Double(vt), tint: p.secondary)
                }
            }
        }
    }
}

// MARK: - Network and disks

private struct NetworkTile: View {
    let ctx: TileContext

    var body: some View {
        let s = ctx.link.stats
        let p = ctx.palette
        SessionCard(title: "Network", symbol: "network", tint: p.cool, palette: p) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 26) {
                    rate("Download", s?.netRx, symbol: "arrow.down", tint: p.cool)
                    rate("Upload", s?.netTx, symbol: "arrow.up", tint: p.warm)
                    Spacer(minLength: 0)
                }
                SessionGraph(values: ctx.recent(ctx.link.history.netRx), second: ctx.recent(ctx.link.history.netTx),
                             tint: p.cool, secondTint: p.warm, slots: ctx.slots)
            }
        }
    }

    private func rate(_ title: String, _ value: Double?, symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: symbol).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(tint)
            Text(LinkFormat.rate(value))
                .font(.system(size: ctx.size == .small ? 20 : 26, weight: .semibold, design: .rounded).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.6)
        }
    }
}

private struct DisksTile: View {
    let ctx: TileContext

    var body: some View {
        let s = ctx.link.stats
        let p = ctx.palette
        SessionCard(title: "Disks", symbol: "internaldrive", tint: p.cool, palette: p) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 16) {
                    TileStat(label: "Read", value: LinkFormat.rate(s?.diskRead), palette: p, tint: p.cool)
                    TileStat(label: "Write", value: LinkFormat.rate(s?.diskWrite), palette: p, tint: p.warm)
                }
                if ctx.size != .small {
                    SessionGraph(values: ctx.recent(ctx.link.history.diskRead), second: ctx.recent(ctx.link.history.diskWrite),
                                 tint: p.cool, secondTint: p.warm, slots: ctx.slots)
                        .frame(maxHeight: 80)
                }
                ForEach(s?.drives ?? []) { d in
                    let fraction = d.total > 0 ? Double(d.used) / Double(d.total) : 0
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(d.name).font(.system(size: 12.5, weight: .semibold))
                            Spacer()
                            Text("\(LinkFormat.bytes(d.total - min(d.used, d.total))) free")
                                .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(p.muted)
                        }
                        SessionBar(fraction: fraction, tint: fraction > 0.9 ? p.warm : p.cool, height: 5)
                    }
                }
            }
        }
    }
}

// MARK: - Temperatures

private struct TempsTile: View {
    let ctx: TileContext

    var body: some View {
        let s = ctx.link.stats
        let p = ctx.palette
        let rows: [(String, Double?, Color)] = [("CPU", s?.cpuTemp, p.primary), ("GPU", s?.gpuTemp, p.secondary),
                                                ("System", s?.sysTemp, p.tertiary)]
        let known = rows.filter { $0.1 != nil }
        let fans = (s?.fans ?? []).prefix(ctx.size == .small ? 1 : 3)
        SessionCard(title: "Temperatures", symbol: "thermometer.medium", tint: p.warm,
                    trailing: (s?.temps?.count).map { "\($0) sensors" }, palette: p) {
            if known.isEmpty {
                unavailable("This PC doesn't report temperatures to Halcyon Link.", p)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(known, id: \.0) { row in
                        let c = row.1 ?? 0
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(row.0).font(.system(size: 12.5, weight: .medium)).foregroundStyle(p.muted)
                                Spacer()
                                Text(Format.temp(c))
                                    .font(.system(size: 20, weight: .semibold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(temperatureColor(c))
                            }
                            SessionBar(fraction: (c - 20) / 80, tint: temperatureColor(c), height: 4)
                        }
                    }
                    ForEach(Array(fans)) { fan in
                        HStack(alignment: .firstTextBaseline) {
                            Label(fan.n, systemImage: "fan").font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(p.muted).lineLimit(1)
                            Spacer()
                            Text(SensorFormat.value(fan.v, fan: true))
                                .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                        }
                    }
                    if ctx.size != .small {
                        SessionGraph(values: ctx.recent(ctx.link.history.cpuTemp), second: ctx.recent(ctx.link.history.gpuTemp),
                                     tint: p.primary, secondTint: p.secondary, slots: ctx.slots)
                    }
                }
            }
        }
    }
}

// MARK: - Cores

private struct CoresTile: View {
    let ctx: TileContext

    var body: some View {
        let cores = ctx.link.stats?.cores ?? []
        let p = ctx.palette
        SessionCard(title: "Cores", symbol: "square.grid.3x3", tint: p.primary,
                    trailing: cores.isEmpty ? nil : "\(cores.count) threads", palette: p) {
            GeometryReader { geo in
                let columns = min(max(cores.count / (ctx.isBig ? 2 : 1), 1), ctx.isWide ? 32 : 8)
                let rows = Int(ceil(Double(cores.count) / Double(max(columns, 1))))
                let spacing: CGFloat = 5
                let cellH = max(10, (geo.size.height - spacing * CGFloat(max(rows - 1, 0))) / CGFloat(max(rows, 1)))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: columns), spacing: spacing) {
                    ForEach(Array(cores.enumerated()), id: \.offset) { _, load in
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.white.opacity(0.06))
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(LinearGradient(colors: [p.primary.opacity(0.55), p.primary],
                                                     startPoint: .bottom, endPoint: .top))
                                .frame(height: max(2, cellH * min(max(load, 0), 1)))
                        }
                        .frame(height: cellH)
                    }
                }
            }
        }
    }
}

// MARK: - Processes

private struct ProcessesTile: View {
    let ctx: TileContext
    @State private var byMemory = false

    var body: some View {
        let p = ctx.palette
        let list = byMemory ? ctx.link.processes.sorted { $0.mem > $1.mem } : ctx.link.processes.sorted { $0.cpu > $1.cpu }
        SessionCard(title: "Processes", symbol: "list.bullet", tint: p.primary, palette: p) {
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    sortButton("CPU", selected: !byMemory) { byMemory = false }
                    sortButton("Memory", selected: byMemory) { byMemory = true }
                    Spacer()
                }
                GeometryReader { geo in
                    let fit = max(1, Int(geo.size.height / 26))
                    VStack(spacing: 0) {
                        if list.isEmpty {
                            Text("Waiting for the PC…").font(.system(size: 13)).foregroundStyle(p.muted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        ForEach(Array(list.prefix(fit))) { proc in
                            HStack(spacing: 8) {
                                Text(proc.name.hasSuffix(".exe") ? String(proc.name.dropLast(4)) : proc.name)
                                    .lineLimit(1)
                                Spacer(minLength: 6)
                                Text(LinkFormat.percent(proc.cpu)).monospacedDigit()
                                    .foregroundStyle(byMemory ? p.muted : p.text)
                                    .frame(width: 44, alignment: .trailing)
                                if ctx.size != .small || ctx.isWide {
                                    Text(LinkFormat.bytes(proc.mem)).monospacedDigit()
                                        .foregroundStyle(byMemory ? p.text : p.muted)
                                        .frame(width: 66, alignment: .trailing)
                                }
                            }
                            .font(.system(size: 12.5))
                            .frame(height: 26)
                            .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1) }
                        }
                    }
                }
            }
        }
    }

    private func sortButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 9).padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(selected ? 0.14 : 0.04)))
                .foregroundStyle(selected ? ctx.palette.text : ctx.palette.muted)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Game

private struct GameTile: View {
    let ctx: TileContext

    var body: some View {
        let p = ctx.palette
        let game = ctx.link.game
        SessionCard(title: "Game", symbol: "gamecontroller.fill", tint: p.tertiary,
                    trailing: game?.isPlaying == true ? game?.api : nil, palette: p) {
            if !ctx.settings.gameStats {
                unavailable("The frame rate counter is off. Turn it on in Customise.", p)
            } else if let game, game.isPlaying {
                playing(game)
            } else {
                GameStateNote(game: game, palette: p, compact: true)
            }
        }
    }

    @ViewBuilder private func playing(_ g: PCGame) -> some View {
        let p = ctx.palette
        let stats: [(String, String)] = [
            ("1% low", GameFormat.fps(g.low1)), ("0.1% low", GameFormat.fps(g.low01)),
            ("Frame time", GameFormat.ms(g.ft)), ("Average", GameFormat.fps(g.avg)),
        ]
        let header = VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                BigReading(value: g.fps.map { String(format: "%.0f", $0) } ?? "--", unit: "FPS", size: ctx.bigNumber,
                           tint: GameFormat.tint(g.fps, p))
            }
            HStack(spacing: 6) {
                Text(g.name ?? "Game").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                SessionClock(since: g.since, palette: p)
            }
        }
        let graph = SessionGraph(values: ctx.recent(ctx.link.history.fps), second: ctx.recent(ctx.link.history.low1),
                                 tint: p.tertiary, secondTint: p.warm, slots: ctx.slots)
        if ctx.isWide {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    header
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 78), alignment: .leading)], alignment: .leading, spacing: 8) {
                        ForEach(stats, id: \.0) { TileStat(label: $0.0, value: $0.1, palette: p) }
                    }
                }
                .frame(width: ctx.isBig ? 230 : 200, alignment: .leading)
                graph
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                header
                HStack(spacing: 14) {
                    ForEach(stats.prefix(2), id: \.0) { TileStat(label: $0.0, value: $0.1, palette: p) }
                }
                graph
            }
        }
    }
}

/// What the game counter is doing when no game is being played, with the way forward.
struct GameStateNote: View {
    let game: PCGame?
    let palette: SessionPalette
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(palette.muted)
            if let last = game?.last {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Last played").font(.system(size: 10.5, weight: .medium)).foregroundStyle(palette.muted)
                    Text(last.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(lastLine(last)).font(.system(size: 12).monospacedDigit()).foregroundStyle(palette.muted)
                }
            }
        }
    }

    private var message: String {
        switch game?.state {
        case "denied":
            return compact ? "Allow Halcyon Link to read frame timings in its settings on the PC."
                           : "Halcyon Link isn't allowed to read frame timings yet. On the PC, open Halcyon Link › Settings › Games, choose Allow, then sign out of Windows and back in."
        case "failed": return "The PC couldn't start its frame counter. It tries again every 30 seconds."
        case "idle": return "Start a game on the PC. Its frame rate shows up here after a few seconds."
        case "off": return "Waiting for the PC's frame counter…"
        case nil: return "Waiting for the PC. Older versions of Halcyon Link don't count frames."
        default: return "No game right now."
        }
    }

    private func lastLine(_ last: PCGame.Last) -> String {
        var parts: [String] = []
        if let a = last.avg { parts.append(String(format: "%.0f FPS average", a)) }
        if let l = last.low1 { parts.append(String(format: "%.0f 1%% low", l)) }
        if let s = last.since, let u = last.until, u > s { parts.append(GameFormat.duration(u - s)) }
        return parts.joined(separator: "  ·  ")
    }
}

/// A running "for 1:23:45" since a time on the PC's clock, ticking once a second.
struct SessionClock: View {
    let since: Double?
    let palette: SessionPalette
    var size: CGFloat = 12.5

    var body: some View {
        if let since {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(GameFormat.duration(context.date.timeIntervalSince1970 - since))
                    .font(.system(size: size, weight: .medium).monospacedDigit())
                    .foregroundStyle(palette.muted)
            }
        }
    }
}

enum GameFormat {
    static func fps(_ v: Double?) -> String { v.map { String(format: "%.0f", $0) } ?? "--" }
    static func ms(_ v: Double?) -> String { v.map { String(format: "%.1f ms", $0) } ?? "--" }

    static func duration(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// Smooth is the palette's green-ish colour; low rates warm up.
    static func tint(_ fps: Double?, _ p: SessionPalette) -> Color {
        guard let fps else { return p.text }
        switch fps {
        case ..<30: return .red
        case ..<55: return p.warm
        default: return p.text
        }
    }
}

// MARK: - Claude

private struct ClaudeTile: View {
    let ctx: TileContext

    var body: some View {
        let p = ctx.palette
        let usage = ctx.link.claude
        SessionCard(title: "Claude on this PC", symbol: "sparkle", tint: p.warm, palette: p) {
            if let usage, usage.shared {
                let today = LinkSession.dayNumber(Date())
                let tokens = (usage.days ?? []).filter { $0.d == today }
                    .reduce(0) { $0 + ($1.i ?? 0) + ($1.o ?? 0) + ($1.w5 ?? 0) + ($1.w1 ?? 0) + ($1.r ?? 0) }
                let now = Date().timeIntervalSince1970
                let working = (usage.sessions ?? []).filter { now - ($0.l ?? 0) < 300 && $0.w != true }.count
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        BigReading(value: ClaudeTile.compact(tokens), size: ctx.size == .small ? 30 : 38)
                        Text("tokens today").font(.system(size: 12)).foregroundStyle(p.muted)
                    }
                    if let w = usage.limits?.five, (w.r ?? .infinity) > now { limit("5-hour limit", w, now) }
                    if let w = usage.limits?.week, (w.r ?? .infinity) > now { limit("Weekly limit", w, now) }
                    if usage.limits == nil {
                        Text(usage.hook == true ? "Plan limits appear after Claude Code's next reply."
                                                : "Connect Claude Code in Halcyon Link to see plan limits.")
                            .font(.system(size: 11.5)).foregroundStyle(p.muted).lineLimit(2)
                    }
                    if tokens == 0 && working == 0 {
                        Text("Counts Claude Code run on the PC. Chats and cloud sessions aren't counted.")
                            .font(.system(size: 11.5)).foregroundStyle(p.muted).lineLimit(3)
                            .help("Claude Code in a terminal, an editor or the Claude app's Code tab on the PC. The PC checks every 10 seconds.")
                    }
                    if working > 0 {
                        Label("\(working) working", systemImage: "circle.fill")
                            .font(.system(size: 11.5)).foregroundStyle(.green)
                    }
                }
            } else if usage != nil {
                unavailable("Turn on “Count this PC's Claude usage on your Mac” in Halcyon Link's settings on the PC.", p)
            } else {
                unavailable(ctx.link.phase == .connected
                            ? "Waiting for the PC. Older versions of Halcyon Link don't share Claude usage."
                            : "Appears once the PC is connected.", p)
            }
        }
    }

    private func limit(_ title: String, _ w: PCClaudeUsage.Window, _ now: Double) -> some View {
        let tint = w.p >= 90 ? Color.red : (w.p >= 70 ? ctx.palette.warm : ctx.palette.primary)
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).foregroundStyle(ctx.palette.muted)
                Spacer()
                Text(String(format: "%.0f%%", w.p)).monospacedDigit().fontWeight(.semibold)
            }
            .font(.system(size: 12))
            SessionBar(fraction: w.p / 100, tint: tint, height: 5)
        }
    }

    static func compact(_ n: Int) -> String {
        let v = Double(n)
        switch v {
        case ..<1_000: return "\(n)"
        case ..<1_000_000: return String(format: "%.1fK", v / 1_000)
        case ..<1_000_000_000: return String(format: "%.1fM", v / 1_000_000)
        default: return String(format: "%.2fB", v / 1_000_000_000)
        }
    }
}

// MARK: - This PC, battery, clock

private struct SystemTile: View {
    let ctx: TileContext

    var body: some View {
        let link = ctx.link
        let p = ctx.palette
        let ram = link.stats?.ramTotal ?? link.info?.ram
        let rows: [(String, String?)] = [
            ("Windows", link.info?.os?.replacingOccurrences(of: "Windows ", with: "")),
            ("Processor", link.info?.cpu), ("Graphics", link.info?.gpu), ("Memory", ram.map { LinkFormat.bytes($0) }),
            ("Up", LinkFormat.uptime(link.stats?.uptime)?.replacingOccurrences(of: "up ", with: "")),
            ("Link", link.latency.map { String(format: "%.0f ms · %@", $0, LinkFormat.rate(link.bandwidth)) }),
        ]
        let shown = rows.filter { $0.1 != nil }
        SessionCard(title: "This PC", symbol: "pc", tint: p.primary, palette: p) {
            // As much as fits: every row and the note, every row, or the first four.
            ViewThatFits(in: .vertical) {
                list(shown, p, note: true)
                list(shown, p, note: false)
                list(Array(shown.prefix(4)), p, note: false)
            }
        }
    }

    private func list(_ rows: [(String, String?)], _ p: SessionPalette, note: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(rows, id: \.0) { r in
                HStack(alignment: .firstTextBaseline) {
                    Text(r.0).foregroundStyle(p.muted).frame(width: 74, alignment: .leading)
                    Text(r.1 ?? "").lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .font(.system(size: 12.5))
            }
            if note {
                Label("End-to-end encrypted, local network only", systemImage: "lock.fill")
                    .font(.system(size: 11)).foregroundStyle(p.muted).lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.top, 2)
            }
        }
    }
}

private struct BatteryTile: View {
    let ctx: TileContext

    var body: some View {
        let s = ctx.link.stats
        let p = ctx.palette
        SessionCard(title: "Battery", symbol: "battery.75percent", tint: p.tertiary, palette: p) {
            if let level = s?.battery {
                VStack(alignment: .leading, spacing: 8) {
                    BigReading(value: percentNumber(level), unit: "%", size: ctx.bigNumber)
                    SessionBar(fraction: level, tint: level < 0.2 ? .red : p.tertiary, height: 8)
                    Text(s?.charging == true ? "Charging" : (s?.onAC == true ? "Plugged in" : "On battery"))
                        .font(.system(size: 12.5)).foregroundStyle(p.muted)
                    if let rate = s?.batteryRate {
                        Text(String(format: "%@ %.1f W", rate >= 0 ? "In" : "Out", abs(rate)))
                            .font(.system(size: 12.5).monospacedDigit()).foregroundStyle(p.muted)
                    }
                }
            } else {
                unavailable(s == nil ? "Waiting for the PC…" : "This PC has no battery.", p)
            }
        }
    }
}

private struct ClockTile: View {
    let ctx: TileContext

    var body: some View {
        let p = ctx.palette
        SessionCard(title: "Clock", symbol: "clock", tint: p.primary, palette: p) {
            TimelineView(.everyMinute) { context in
                VStack(alignment: .leading, spacing: 4) {
                    Spacer(minLength: 0)
                    Text(context.date.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: ctx.bigNumber + 8, weight: .semibold, design: .rounded).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.5)
                    Text(context.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                        .font(.system(size: 14)).foregroundStyle(p.muted)
                    Spacer(minLength: 0)
                }
            }
        }
    }
}
