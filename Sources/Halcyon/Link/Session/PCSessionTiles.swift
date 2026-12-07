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
        case .mixer: MixerTile(ctx: ctx)
        case .claude: ClaudeTile(ctx: ctx)
        case .system: SystemTile(ctx: ctx)
        case .battery: BatteryTile(ctx: ctx)
        case .clock: ClockTile(ctx: ctx)
        }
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
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
        SessionCard(title: "Power draw", symbol: "bolt.fill", tint: p.warm,
                    trailing: s?.sysPower != nil ? "Whole system" : (s?.totalPower != nil ? "CPU + GPU" : nil), palette: p) {
            if let total = s?.totalPower {
                VStack(alignment: .leading, spacing: 8) {
                    BigReading(value: String(format: "%.0f", total), unit: "W", size: ctx.bigNumber)
                    HStack(spacing: 16) {
                        if let w = s?.cpuPower { TileStat(label: "CPU", value: String(format: "%.0f W", w), palette: p, tint: p.primary) }
                        if let w = s?.gpuPower { TileStat(label: "GPU", value: String(format: "%.0f W", w), palette: p, tint: p.secondary) }
                        if let r = s?.batteryRate, s?.onAC == false {
                            TileStat(label: "Battery", value: String(format: "%.0f W", abs(r)), palette: p)
                        }
                    }
                    SessionGraph(values: ctx.recent(ctx.link.history.power), tint: p.warm, slots: ctx.slots)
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
        SessionCard(title: "Temperatures", symbol: "thermometer.medium", tint: p.warm, palette: p) {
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

// MARK: - Mixer

private struct MixerTile: View {
    let ctx: TileContext

    var body: some View {
        let link = ctx.link
        let p = ctx.palette
        let device = link.audio?.devices.first { $0.isDefault == true } ?? link.audio?.devices.first
        let sessions = (link.audio?.sessions ?? []).filter { device == nil || $0.dev == nil || $0.dev == device?.id }
        SessionCard(title: "Volume mixer", symbol: "slider.vertical.3", tint: p.primary, palette: p) {
            if let device {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Menu {
                                ForEach(link.audio?.devices ?? []) { d in
                                    Button {
                                        link.makeDefaultDevice(d.id)
                                    } label: {
                                        if d.isDefault == true { Label(d.name, systemImage: "checkmark") } else { Text(d.name) }
                                    }
                                }
                            } label: {
                                Text(device.name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            .help("Switch the PC's output")
                            Spacer()
                        }
                        row(name: "Master", icon: nil, symbol: device.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                            volume: device.volume, muted: device.muted, level: link.levels?.d?[device.id],
                            set: { link.setDeviceVolume(device.id, $0) }, mute: { link.toggleDeviceMute(device.id) })
                        ForEach(sessions) { session in
                            row(name: session.name, icon: AppIcons.remoteIcon(session.icon, key: session.id),
                                symbol: "app.dashed", volume: session.volume, muted: session.muted,
                                level: link.levels?.s?[session.id],
                                set: { link.setSessionVolume(session.id, $0) }, mute: { link.toggleSessionMute(session.id) })
                        }
                    }
                }
            } else {
                Text(link.phase == .connected ? "Loading the PC's mixer…" : "The mixer appears once the PC is connected.")
                    .font(.system(size: 13)).foregroundStyle(p.muted)
            }
        }
    }

    private func row(name: String, icon: NSImage?, symbol: String, volume: Double, muted: Bool, level: Double?,
                     set: @escaping (Double) -> Void, mute: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Button(action: mute) {
                    Group {
                        if let icon {
                            Image(nsImage: icon).resizable().interpolation(.high)
                        } else {
                            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                        }
                    }
                    .frame(width: 18, height: 18)
                    .opacity(muted ? 0.4 : 1)
                }
                .buttonStyle(.plain)
                .help(muted ? "Unmute" : "Mute")
                Text(name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    .foregroundStyle(muted ? ctx.palette.muted : ctx.palette.text)
                Spacer()
                Text(muted ? "Muted" : String(format: "%.0f", volume * 100))
                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(ctx.palette.muted)
            }
            VolumeSlider(value: Binding(get: { volume }, set: set), level: ctx.settings.liveMeters ? level : nil,
                         muted: muted, tint: ctx.palette.primary)
                .frame(height: 16)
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
                            .font(.system(size: 11.5)).foregroundStyle(p.muted).fixedSize(horizontal: false, vertical: true)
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
        SessionCard(title: "This PC", symbol: "pc", tint: p.primary, palette: p) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(rows.filter { $0.1 != nil }, id: \.0) { r in
                    HStack(alignment: .firstTextBaseline) {
                        Text(r.0).foregroundStyle(p.muted).frame(width: 74, alignment: .leading)
                        Text(r.1 ?? "").lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 12.5))
                }
                Spacer(minLength: 0)
                Label("End-to-end encrypted, local network only", systemImage: "lock.fill")
                    .font(.system(size: 11)).foregroundStyle(p.muted).lineLimit(1).minimumScaleFactor(0.8)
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
