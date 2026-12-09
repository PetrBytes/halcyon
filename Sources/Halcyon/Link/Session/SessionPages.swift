import HalcyonLink
import SystemMetrics
import SwiftUI

/// The in-depth pages of the PC session, one per device. Clicks lead further in: a core, a
/// sensor, a program or a disk opens its own graph.
struct SessionPageView: View {
    let page: SessionPage
    let palette: SessionPalette
    let settings: PCSessionSettings

    var body: some View {
        let env = PageEnv(palette: palette, settings: settings)
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 16) {
                switch page {
                case .overview: EmptyView()
                case .cpu: CPUPage(env: env)
                case .gpu: GPUPage(env: env)
                case .memory: MemoryPage(env: env)
                case let .disk(i): DiskPage(env: env, index: i)
                case .network: NetworkPage(env: env)
                case .power: PowerPage(env: env)
                case .sensors: SensorsPage(env: env)
                case .game: GamePage(env: env)
                case .processes: ProcessesPage(env: env)
                case .claude: ClaudePage(env: env)
                case .system: SystemPage(env: env)
                }
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 24)
            .frame(maxWidth: 1500, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Each page starts with its own state (the core or program it was following).
        .id(page)
    }
}

struct PageEnv {
    let palette: SessionPalette
    let settings: PCSessionSettings
    var link: LinkSession { .shared }
    var slots: Int { max(20, settings.graphSeconds / max(settings.every, 1)) }
    var step: Double { Double(max(settings.every, 1)) }

    /// A reading over the whole session.
    @MainActor func session(_ name: String) -> PCHistory.Running? { link.history.session[name] }

    /// Average, highest and (optionally) share above a level of a session-long reading.
    @MainActor func summary(_ name: String, _ format: (Double) -> String, above: Double? = nil,
                 aboveLabel: String = "") -> [SummaryRow.Item] {
        guard let r = session(name), let avg = r.average, let high = r.highest else { return [] }
        var items = [SummaryRow.Item(label: "Average", value: format(avg)),
                     SummaryRow.Item(label: "Highest", value: format(high))]
        if let above, let share = r.share(above: above) {
            items.append(SummaryRow.Item(label: aboveLabel, value: String(format: "%.0f%%", share * 100)))
        }
        return items
    }

    /// Colours for any number of lines.
    func tint(_ i: Int) -> Color {
        let all = [palette.primary, palette.secondary, palette.tertiary, palette.warm, palette.cool,
                   Color(p3: 0xFF5FA2), Color(p3: 0xC7F25A), Color(p3: 0x7FD8FF)]
        return all[i % all.count]
    }

    func chart(_ series: [ChartSeries], max: Double? = nil, format: @escaping (Double) -> String,
               fill: Bool = true, chips: Bool = true) -> SessionChart {
        SessionChart(series: series, maxValue: max, slots: slots, step: step, format: format, palette: palette, fill: fill,
                     showChips: chips)
    }
}

enum PageFormat {
    static func percent(_ v: Double) -> String { String(format: "%.0f%%", v * 100) }
    static func rate(_ v: Double) -> String { LinkFormat.rate(v) }
    static func watts(_ v: Double) -> String { String(format: "%.0f W", v) }
    static func mhz(_ v: Double) -> String { LinkFormat.clock(v) ?? "--" }
    static func temp(_ v: Double) -> String { Format.temp(v) }
    static func bytes(_ v: Double) -> String { LinkFormat.bytes(UInt64(max(v, 0))) }
    static func fps(_ v: Double) -> String { String(format: "%.0f", v) }
    static func ms(_ v: Double) -> String { String(format: "%.1f ms", v) }

    /// A link speed in bits per second.
    static func bits(_ v: UInt64?) -> String? {
        guard let v, v > 0 else { return nil }
        let d = Double(v)
        if d >= 1e9 { return String(format: d.truncatingRemainder(dividingBy: 1e9) == 0 ? "%.0f Gb/s" : "%.1f Gb/s", d / 1e9) }
        return String(format: "%.0f Mb/s", d / 1e6)
    }

    static func cache(_ v: UInt64?) -> String? {
        guard let v, v > 0 else { return nil }
        return v >= 1 << 20 ? "\(v >> 20) MB" : "\(v >> 10) KB"
    }
}

// MARK: - Building blocks

/// The top of a page: the device, what it is, and its main reading.
private struct SessionPageHeader: View {
    let symbol: String
    let title: String
    var subtitle: String?
    let tint: Color
    var value: String?
    var unit: String?
    let palette: SessionPalette

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 46, height: 46)
                .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(tint.opacity(0.15)))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(tint.opacity(0.35)))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 26, weight: .semibold, design: .rounded))
                if let subtitle {
                    Text(subtitle).font(.system(size: 13)).foregroundStyle(palette.muted).lineLimit(1)
                }
            }
            Spacer(minLength: 10)
            if let value {
                BigReading(value: value, unit: unit, size: 44, tint: palette.text)
            }
        }
        .padding(.top, 2)
    }
}

/// Label and value pairs in columns, like a spec sheet.
private struct StatSheet: View {
    let rows: [(String, String?)]
    let palette: SessionPalette
    var columns = 2

    var body: some View {
        let shown = rows.compactMap { r in r.1.map { (r.0, $0) } }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .topLeading), count: columns),
                  alignment: .leading, spacing: 12) {
            ForEach(shown, id: \.0) { row in
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.0).font(.system(size: 11)).foregroundStyle(palette.muted).lineLimit(1)
                    Text(row.1).font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
            }
        }
    }
}

/// A small chart of one reading, for the row under a page's main chart.
private struct MiniChart: View {
    let env: PageEnv
    let title: String
    let symbol: String
    let tint: Color
    let history: MetricHistory
    var max: Double?
    let format: (Double) -> String

    var body: some View {
        SessionCard(title: title, symbol: symbol, tint: tint, trailing: history.last.map(format), palette: env.palette) {
            env.chart([ChartSeries(id: title, name: title, values: history.values, tint: tint)], max: max, format: format)
                .frame(height: 120)
        }
    }
}

/// A row of small charts that skips readings the PC doesn't send.
private struct MiniCharts: View {
    let env: PageEnv
    let charts: [MiniChart]

    var body: some View {
        let shown = charts.filter { $0.history.count > 1 }
        if !shown.isEmpty {
            HStack(alignment: .top, spacing: 16) {
                ForEach(Array(shown.enumerated()), id: \.offset) { $0.element }
            }
        }
    }
}

/// The programs using the most of something. A click opens the program on the Processes page.
private struct TopProcesses: View {
    enum By { case cpu, memory, gpu }
    let env: PageEnv
    let by: By

    var body: some View {
        let p = env.palette
        let list = env.link.processes.sorted { value($0) > value($1) }.prefix(6)
        SessionCard(title: "Using the most", symbol: "list.bullet", tint: p.primary, trailing: "Click one for its history",
                    palette: p) {
            VStack(spacing: 0) {
                if list.isEmpty {
                    Text("Waiting for the PC…").font(.system(size: 13)).foregroundStyle(p.muted)
                }
                ForEach(Array(list)) { proc in
                    Button {
                        PCSessionStore.shared.focus = proc.name
                        PCSessionStore.shared.open(.processes)
                    } label: {
                        HStack(spacing: 10) {
                            Text(ProcessesPage.display(proc.name)).lineLimit(1)
                            Spacer(minLength: 8)
                            SessionBar(fraction: fraction(proc), tint: p.primary, height: 5).frame(width: 120)
                            Text(text(proc)).monospacedDigit().frame(width: 74, alignment: .trailing)
                        }
                        .font(.system(size: 13))
                        .frame(height: 30)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1) }
                }
            }
        }
    }

    private func value(_ p: PCProcess) -> Double {
        switch by {
        case .cpu: return p.cpu
        case .memory: return Double(p.mem)
        case .gpu: return p.gpu ?? 0
        }
    }

    private func fraction(_ p: PCProcess) -> Double {
        switch by {
        case .cpu: return p.cpu
        case .gpu: return p.gpu ?? 0
        case .memory:
            let total = env.link.stats?.ramTotal ?? env.link.info?.ram ?? 0
            return total > 0 ? Double(p.mem) / Double(total) : 0
        }
    }

    private func text(_ p: PCProcess) -> String {
        by == .memory ? LinkFormat.bytes(p.mem) : LinkFormat.percent(by == .cpu ? p.cpu : (p.gpu ?? 0))
    }
}

// MARK: - CPU

private struct CPUPage: View {
    let env: PageEnv
    @State private var core: Int?

    var body: some View {
        let link = env.link, p = env.palette
        let s = link.stats, info = link.info, h = link.history
        let logical = info?.cores ?? s?.cores?.count
        SessionPageHeader(symbol: "cpu", title: "CPU", subtitle: info?.cpu, tint: p.primary,
                   value: s?.cpu.map { String(format: "%.0f", $0 * 100) }, unit: "%", palette: p)
        SummaryRow(palette: p, items: summary(s?.cores))
        HStack(alignment: .top, spacing: 16) {
            SessionCard(title: core.map { "Logical processor \($0)" } ?? "Utilisation", symbol: "waveform.path.ecg",
                        tint: p.primary, trailing: core == nil ? nil : "Click it again to go back", palette: p) {
                env.chart(series(h), max: 1, format: PageFormat.percent)
                    .frame(height: 250)
            }
            SessionCard(title: "Details", symbol: "info.circle", tint: p.primary, palette: p) {
                StatSheet(rows: [
                    ("Utilisation", s?.cpu.map(PageFormat.percent)),
                    ("Speed", LinkFormat.clock(s?.cpuMHz)),
                    ("Base speed", LinkFormat.clock(info?.cpuBaseMHz)),
                    ("Temperature", s?.cpuTemp.map(PageFormat.temp)),
                    ("Power", LinkFormat.watts(s?.cpuPower)),
                    ("Processes", s?.processes.map { "\($0)" }),
                    ("Threads", s?.threads.map { $0.formatted() }),
                    ("Handles", s?.handles.map { $0.formatted() }),
                    ("Sockets", info?.sockets.map { "\($0)" }),
                    ("Cores", info?.physicalCores.map { "\($0)" }),
                    ("Logical processors", logical.map { "\($0)" }),
                    ("Virtualisation", info?.virtualization.map { $0 ? "On" : "Off" }),
                    ("L1 cache", PageFormat.cache(info?.l1)),
                    ("L2 cache", PageFormat.cache(info?.l2)),
                    ("L3 cache", PageFormat.cache(info?.l3)),
                    ("Up time", LinkFormat.uptime(s?.uptime)?.replacingOccurrences(of: "up ", with: "")),
                ], palette: p)
            }
            .frame(width: 330)
        }
        if !h.cores.isEmpty {
            SessionCard(title: "Each logical processor", symbol: "square.grid.3x3", tint: p.primary,
                        trailing: "Click one to follow it", palette: p) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: 8)], spacing: 8) {
                    ForEach(Array(h.cores.enumerated()), id: \.offset) { i, history in
                        CoreCell(index: i, history: history, selected: core == i, env: env) {
                            core = core == i ? nil : i
                        }
                    }
                }
            }
        }
        MiniCharts(env: env, charts: [
            MiniChart(env: env, title: "Clock", symbol: "speedometer", tint: p.primary, history: h.cpuClock, format: PageFormat.mhz),
            MiniChart(env: env, title: "Temperature", symbol: "thermometer.medium", tint: p.warm, history: h.cpuTemp,
                      format: PageFormat.temp),
            MiniChart(env: env, title: "Power", symbol: "bolt.fill", tint: p.warm, history: h.cpuPower, format: PageFormat.watts),
        ])
        TopProcesses(env: env, by: .cpu)
    }

    private func summary(_ cores: [Double]?) -> [SummaryRow.Item] {
        var items = env.summary("cpu", PageFormat.percent, above: 0.8, aboveLabel: "At 80% or more")
        if let cores, let top = cores.indices.max(by: { cores[$0] < cores[$1] }) {
            items.append(SummaryRow.Item(label: "Busiest core now", value: PageFormat.percent(cores[top]), detail: "Logical processor \(top)"))
        }
        if let t = env.session("cpuTemp")?.highest {
            items.append(SummaryRow.Item(label: "Hottest", value: PageFormat.temp(t)))
        }
        if let m = env.session("cpuMHz")?.highest {
            items.append(SummaryRow.Item(label: "Fastest clock", value: PageFormat.mhz(m)))
        }
        return items
    }

    private func series(_ h: PCHistory) -> [ChartSeries] {
        let total = ChartSeries(id: "total", name: "All", values: h.cpu.values, tint: env.palette.primary)
        guard let core, h.cores.indices.contains(core) else { return [total] }
        return [ChartSeries(id: "core", name: "Processor \(core)", values: h.cores[core].values, tint: env.palette.tertiary),
                ChartSeries(id: "total", name: "All", values: h.cpu.values, tint: env.palette.primary, dashed: true)]
    }

    private struct CoreCell: View {
        let index: Int
        let history: MetricHistory
        let selected: Bool
        let env: PageEnv
        let action: () -> Void

        var body: some View {
            let p = env.palette
            Button(action: action) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("\(index)").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(p.muted)
                        Spacer()
                        Text(history.last.map(PageFormat.percent) ?? "--")
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    }
                    SessionSparkline(values: history.values, maxValue: 1,
                                     tint: selected ? p.tertiary : LinkFormat.loadColor(history.last ?? 0).mix(p.primary),
                                     slots: env.slots)
                        .frame(height: 34)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? p.tertiary.opacity(0.16) : Color.white.opacity(0.04)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? p.tertiary.opacity(0.6) : Color.white.opacity(0.06)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Processor \(index)")
        }
    }
}

private extension Color {
    /// Load colours stay in the session's palette until a core works hard.
    func mix(_ calm: Color) -> Color { self == .green ? calm : self }
}

// MARK: - GPU

private struct GPUPage: View {
    let env: PageEnv

    var body: some View {
        let link = env.link, p = env.palette
        let s = link.stats, info = link.info, h = link.history
        let vramTotal = s?.vramTotal ?? info?.vram
        SessionPageHeader(symbol: "rectangle.3.group", title: "GPU", subtitle: info?.gpu, tint: p.secondary,
                   value: s?.gpu.map { String(format: "%.0f", $0 * 100) }, unit: "%", palette: p)
        SummaryRow(palette: p, items: summary())
        HStack(alignment: .top, spacing: 16) {
            SessionCard(title: "Utilisation", symbol: "waveform.path.ecg", tint: p.secondary, palette: p) {
                env.chart([ChartSeries(id: "gpu", name: "Graphics", values: h.gpu.values, tint: p.secondary),
                           ChartSeries(id: "vram", name: "Graphics memory", values: h.vram.values, tint: p.tertiary)],
                          max: 1, format: PageFormat.percent)
                    .frame(height: 250)
            }
            SessionCard(title: "Details", symbol: "info.circle", tint: p.secondary, palette: p) {
                StatSheet(rows: [
                    ("Utilisation", s?.gpu.map(PageFormat.percent)),
                    ("Graphics memory", s?.vramUsed.map { "\(LinkFormat.bytes($0)) of \(LinkFormat.bytes(vramTotal))" }),
                    ("Core clock", LinkFormat.clock(s?.gpuMHz)),
                    ("Memory clock", LinkFormat.clock(s?.gpuMemMHz)),
                    ("Memory controller", s?.gpuMemBusy.map(PageFormat.percent)),
                    ("Video encode", s?.gpuEnc.map(PageFormat.percent)),
                    ("Video decode", s?.gpuDec.map(PageFormat.percent)),
                    ("Temperature", s?.gpuTemp.map(PageFormat.temp)),
                    ("Power", LinkFormat.watts(s?.gpuPower)),
                    ("Power limit", LinkFormat.watts(s?.gpuPowerLimit)),
                    ("Fan", s?.gpuFan.map(PageFormat.percent)),
                ], palette: p)
            }
            .frame(width: 330)
        }
        if let w = s?.gpuPower, let limit = s?.gpuPowerLimit, limit > 0 {
            SessionCard(title: "Power against its limit", symbol: "bolt.fill", tint: p.warm,
                        trailing: String(format: "%.0f of %.0f W", w, limit), palette: p) {
                SessionBar(fraction: w / limit, tint: w / limit > 0.95 ? p.warm : p.secondary, height: 10)
            }
        }
        let gpuSensors: [(String, String?)] =
            (s?.temps ?? []).filter { $0.kind == .gpu }.map { x -> (String, String?) in (x.n, SensorFormat.value(x.v, fan: false)) }
            + (s?.fans ?? []).filter { $0.kind == .gpu }.map { x -> (String, String?) in (x.n, SensorFormat.value(x.v, fan: true)) }
        if gpuSensors.count > 1 {
            SessionCard(title: "Its sensors", symbol: "thermometer.medium", tint: p.warm, palette: p) {
                StatSheet(rows: gpuSensors, palette: p, columns: 4)
            }
        }
        MiniCharts(env: env, charts: [
            MiniChart(env: env, title: "Temperature", symbol: "thermometer.medium", tint: p.warm, history: h.gpuTemp,
                      format: PageFormat.temp),
            MiniChart(env: env, title: "Power", symbol: "bolt.fill", tint: p.warm, history: h.gpuPower, format: PageFormat.watts),
            MiniChart(env: env, title: "Clock", symbol: "speedometer", tint: p.secondary, history: h.gpuClock, format: PageFormat.mhz),
        ])
        TopProcesses(env: env, by: .gpu)
    }
}

extension GPUPage {
    fileprivate func summary() -> [SummaryRow.Item] {
        var items = env.summary("gpu", PageFormat.percent, above: 0.8, aboveLabel: "At 80% or more")
        if let t = env.session("gpuTemp")?.highest { items.append(.init(label: "Hottest", value: PageFormat.temp(t))) }
        if let w = env.session("gpuPower")?.highest { items.append(.init(label: "Most power", value: PageFormat.watts(w))) }
        if let v = env.session("vram")?.highest { items.append(.init(label: "Most memory", value: PageFormat.bytes(v))) }
        return items
    }
}

// MARK: - Memory

private struct MemoryPage: View {
    let env: PageEnv

    var body: some View {
        let link = env.link, p = env.palette
        let s = link.stats, info = link.info, h = link.history
        let total = s?.ramTotal ?? info?.ram
        SessionPageHeader(symbol: "memorychip", title: "Memory", subtitle: total.map { "\(LinkFormat.bytes($0)) installed" },
                   tint: p.tertiary, value: h.memory.last.map { String(format: "%.0f", $0 * 100) }, unit: "%", palette: p)
        SummaryRow(palette: p, items: summary(total))
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 16) {
                SessionCard(title: "In use", symbol: "waveform.path.ecg", tint: p.tertiary, palette: p) {
                    env.chart([ChartSeries(id: "ram", name: "Memory", values: h.memory.values, tint: p.tertiary),
                               ChartSeries(id: "vram", name: "Graphics memory", values: h.vram.values, tint: p.secondary)],
                              max: 1, format: PageFormat.percent)
                        .frame(height: 220)
                }
                if let total, total > 0, let used = s?.ramUsed {
                    SessionCard(title: "Where it goes", symbol: "chart.bar.fill", tint: p.tertiary, palette: p) {
                        Composition(total: total, used: used, cached: s?.cached, palette: p)
                    }
                }
            }
            SessionCard(title: "Details", symbol: "info.circle", tint: p.tertiary, palette: p) {
                StatSheet(rows: [
                    ("In use", s?.ramUsed.map { LinkFormat.bytes($0) }),
                    ("Available", total.flatMap { t in s?.ramUsed.map { LinkFormat.bytes(t - min($0, t)) } }),
                    ("Cached", s?.cached.map { LinkFormat.bytes($0) }),
                    ("Committed", s?.commit.map { "\(LinkFormat.bytes($0)) of \(LinkFormat.bytes(s?.commitLimit))" }),
                    ("Paged pool", s?.pagedPool.map { LinkFormat.bytes($0) }),
                    ("Non-paged pool", s?.nonpagedPool.map { LinkFormat.bytes($0) }),
                    ("Speed", info?.ramSpeed.map { "\($0) MT/s" }),
                    ("Type", info?.ramType),
                    ("Form factor", info?.ramForm),
                    ("Slots used", info?.ramSlots.map { "\(info?.ramSlotsUsed ?? 0) of \($0)" }),
                ], palette: p)
            }
            .frame(width: 330)
        }
        TopProcesses(env: env, by: .memory)
    }

    private func summary(_ total: UInt64?) -> [SummaryRow.Item] {
        var items = env.summary("memory", PageFormat.percent)
        if let f = env.session("memory")?.highest, let total {
            items.append(.init(label: "Least free", value: LinkFormat.bytes(UInt64(Double(total) * max(0, 1 - f)))))
        }
        if let c = env.session("commit")?.highest { items.append(.init(label: "Most committed", value: PageFormat.percent(c))) }
        return items
    }

    private struct Composition: View {
        let total: UInt64
        let used: UInt64
        let cached: UInt64?
        let palette: SessionPalette

        var body: some View {
            let t = Double(total)
            let u = min(Double(used), t)
            let c = min(Double(cached ?? 0), t - u)
            let parts: [(String, Double, Color)] = [("In use", u, palette.tertiary), ("Cached", c, palette.cool),
                                                    ("Free", max(t - u - c, 0), Color.white.opacity(0.12))]
            VStack(alignment: .leading, spacing: 10) {
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        ForEach(parts, id: \.0) { part in
                            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(part.2)
                                .frame(width: max(0, (geo.size.width - 4) * part.1 / t))
                        }
                    }
                }
                .frame(height: 18)
                HStack(spacing: 18) {
                    ForEach(parts, id: \.0) { part in
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2).fill(part.2).frame(width: 10, height: 10)
                            Text(part.0).foregroundStyle(palette.muted)
                            Text(LinkFormat.bytes(UInt64(part.1))).monospacedDigit()
                        }
                        .font(.system(size: 12))
                    }
                }
            }
        }
    }
}

// MARK: - Disks

private struct DiskPage: View {
    let env: PageEnv
    let index: Int

    var body: some View {
        let link = env.link, p = env.palette
        let s = link.stats, info = link.info, h = link.history
        let io = s?.disks?.first { $0.i == index }
        let model = info?.disk(index)
        let history = h.disks[index]
        let letters = io?.letters.map { " (\($0))" } ?? ""
        let all = s?.disks ?? []
        if all.count > 1 {
            HStack(spacing: 6) {
                ForEach(all) { d in
                    let on = d.i == index
                    Button { PCSessionStore.shared.open(.disk(d.i)) } label: {
                        Text("Disk \(d.i)\(d.letters.map { " (\($0))" } ?? "")")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 11).padding(.vertical, 5)
                            .background(Capsule().fill(on ? p.cool.opacity(0.25) : Color.white.opacity(0.06)))
                            .overlay(Capsule().strokeBorder(on ? p.cool.opacity(0.6) : Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        SessionPageHeader(symbol: model?.ssd == false ? "internaldrive" : "internaldrive.fill", title: "Disk \(index)\(letters)",
                   subtitle: [model?.model, model?.kind].compactMap { $0 }.joined(separator: "  ·  "),
                   tint: p.cool, value: io.map { String(format: "%.0f", $0.a * 100) }, unit: "% active", palette: p)
        SummaryRow(palette: p, items: summary())
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 16) {
                SessionCard(title: "Transfer rate", symbol: "arrow.up.arrow.down", tint: p.cool, palette: p) {
                    env.chart([ChartSeries(id: "r", name: "Read", values: history?.io.a.values ?? h.diskRead.values, tint: p.cool),
                               ChartSeries(id: "w", name: "Write", values: history?.io.b.values ?? h.diskWrite.values,
                                           tint: p.warm)],
                              format: PageFormat.rate)
                        .frame(height: 210)
                }
                if let active = history?.active, active.count > 1 {
                    SessionCard(title: "Active time", symbol: "gauge.with.dots.needle.33percent", tint: p.cool, palette: p) {
                        env.chart([ChartSeries(id: "a", name: "Active", values: active.values, tint: p.cool)], max: 1,
                                  format: PageFormat.percent)
                            .frame(height: 120)
                    }
                }
            }
            SessionCard(title: "Details", symbol: "info.circle", tint: p.cool, palette: p) {
                VStack(alignment: .leading, spacing: 16) {
                    StatSheet(rows: [
                        ("Active time", io.map { PageFormat.percent($0.a) }),
                        ("Temperature", io?.temp.map(PageFormat.temp)),
                        ("Read speed", io.map { LinkFormat.rate($0.r) }),
                        ("Write speed", io.map { LinkFormat.rate($0.w) }),
                        ("Read this session", history.map { PageFormat.bytes($0.io.totalA) }),
                        ("Written this session", history.map { PageFormat.bytes($0.io.totalB) }),
                        ("Capacity", model?.size.map { LinkFormat.bytes($0) }),
                        ("Type", model?.kind),
                    ], palette: p)
                    volumes(io?.letters, drives: s?.drives ?? [])
                }
            }
            .frame(width: 330)
        }
    }

    private func summary() -> [SummaryRow.Item] {
        var items = env.summary("disk.\(index).active", PageFormat.percent, above: 0.9, aboveLabel: "At 90% busy or more")
        if let r = env.session("disk.\(index).read")?.highest { items.append(.init(label: "Fastest read", value: PageFormat.rate(r))) }
        if let w = env.session("disk.\(index).write")?.highest { items.append(.init(label: "Fastest write", value: PageFormat.rate(w))) }
        return items
    }

    @ViewBuilder private func volumes(_ letters: String?, drives: [PCDrive]) -> some View {
        let names = Set((letters ?? "").split(separator: " ").map { String($0) })
        let mine = drives.filter { names.contains($0.name) }
        if !mine.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Volumes").font(.system(size: 11)).foregroundStyle(env.palette.muted)
                ForEach(mine) { d in
                    let f = d.total > 0 ? Double(d.used) / Double(d.total) : 0
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(d.name).font(.system(size: 13, weight: .semibold))
                            Spacer()
                            Text("\(LinkFormat.bytes(d.total - min(d.used, d.total))) free of \(LinkFormat.bytes(d.total))")
                                .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(env.palette.muted)
                        }
                        SessionBar(fraction: f, tint: f > 0.9 ? env.palette.warm : env.palette.cool, height: 6)
                    }
                }
            }
        }
    }
}

// MARK: - Network

private struct NetworkPage: View {
    let env: PageEnv

    var body: some View {
        let link = env.link, p = env.palette
        let s = link.stats, h = link.history
        SessionPageHeader(symbol: "network", title: "Network", subtitle: "This session  ↓ \(PageFormat.bytes(h.received))  ↑ \(PageFormat.bytes(h.sent))",
                   tint: p.cool, value: LinkFormat.rate(s?.netRx), palette: p)
        SummaryRow(palette: p, items: summary())
        SessionCard(title: "All adapters", symbol: "waveform.path.ecg", tint: p.cool, palette: p) {
            env.chart([ChartSeries(id: "rx", name: "Download", values: h.netRx.values, tint: p.cool),
                       ChartSeries(id: "tx", name: "Upload", values: h.netTx.values, tint: p.warm)],
                      format: PageFormat.rate)
                .frame(height: 220)
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 420), spacing: 16, alignment: .top)], spacing: 16) {
            ForEach(s?.nets ?? []) { n in
                adapter(n, h.nets[n.name])
            }
        }
    }

    private func summary() -> [SummaryRow.Item] {
        var items: [SummaryRow.Item] = []
        if let r = env.session("netRx") {
            if let a = r.average { items.append(.init(label: "Average down", value: PageFormat.rate(a))) }
            if let h = r.highest { items.append(.init(label: "Fastest down", value: PageFormat.rate(h))) }
        }
        if let t = env.session("netTx") {
            if let a = t.average { items.append(.init(label: "Average up", value: PageFormat.rate(a))) }
            if let h = t.highest { items.append(.init(label: "Fastest up", value: PageFormat.rate(h))) }
        }
        return items
    }

    private func adapter(_ n: PCNetIO, _ h: PCHistory.Pair?) -> some View {
        let p = env.palette
        let kind = n.kind == "w" ? "Wi-Fi" : (n.kind == "e" ? "Ethernet" : "Adapter")
        return SessionCard(title: n.name, symbol: n.symbol, tint: p.cool, trailing: kind, palette: p) {
            VStack(alignment: .leading, spacing: 12) {
                StatSheet(rows: [
                    ("Download", LinkFormat.rate(n.rx)),
                    ("Upload", LinkFormat.rate(n.tx)),
                    ("Link speed", PageFormat.bits(n.speed)),
                    ("IPv4 address", n.ip),
                    ("Received this session", h.map { PageFormat.bytes($0.totalA) }),
                    ("Sent this session", h.map { PageFormat.bytes($0.totalB) }),
                ], palette: p, columns: 3)
                env.chart([ChartSeries(id: "rx", name: "Download", values: h?.a.values ?? [], tint: p.cool),
                           ChartSeries(id: "tx", name: "Upload", values: h?.b.values ?? [], tint: p.warm)],
                          format: PageFormat.rate)
                    .frame(height: 140)
            }
        }
    }
}

// MARK: - Power

private struct PowerPage: View {
    let env: PageEnv

    var body: some View {
        let link = env.link, p = env.palette
        let s = link.stats, h = link.history
        let hours = h.since.map { Date().timeIntervalSince($0) / 3600 } ?? 0
        let available = PowerSeries.available(h)
        let chosen = available.filter { env.settings.powerSeries.contains($0.rawValue) }
        SessionPageHeader(symbol: "bolt.fill", title: "Power draw", subtitle: PowerFormat.source(s?.power, s),
                   tint: p.warm, value: s?.totalPower.map { String(format: "%.0f", $0) }, unit: "W", palette: p)
        if s?.totalPower == nil {
            SessionCard(title: "Not reported", symbol: "bolt.slash", tint: p.warm, palette: p) {
                Text("This PC doesn't report its power draw. NVIDIA graphics cards and most Intel and AMD processors do; HWiNFO adds the rest.")
                    .font(.system(size: 13)).foregroundStyle(p.muted)
            }
        } else {
            SummaryRow(palette: p, title: s?.energy == nil ? "This session" : "Energy", items: energyItems(s, h, hours))
            HStack(alignment: .top, spacing: 16) {
                SessionCard(title: "Watts", symbol: "waveform.path.ecg", tint: p.warm,
                            trailing: "Pick the lines to draw", palette: p) {
                    VStack(alignment: .leading, spacing: 10) {
                        PowerSeriesPicker(available: available, palette: p) { $0.history(h)?.last }
                        env.chart((chosen.isEmpty ? [PowerSeries.total] : chosen).compactMap { series in
                            series.history(h).map {
                                ChartSeries(id: series.rawValue, name: series.title, values: $0.values, tint: series.tint(p))
                            }
                        }, format: PageFormat.watts, fill: chosen.first == .total, chips: false)
                        .frame(height: 260)
                    }
                }
                SessionCard(title: "Details", symbol: "info.circle", tint: p.warm, palette: p) {
                    StatSheet(rows: [
                        ("Now", s?.totalPower.map(PageFormat.watts)),
                        ("Highest this session", h.session["power"]?.highest.map(PageFormat.watts)),
                        ("Average this session", h.session["power"]?.average.map(PageFormat.watts)),
                        ("Lowest this session", h.session["power"]?.lowest.map(PageFormat.watts)),
                        ("CPU", LinkFormat.watts(s?.cpuPower)),
                        ("GPU", LinkFormat.watts(s?.gpuPower)),
                        ("GPU limit", LinkFormat.watts(s?.gpuPowerLimit)),
                        ("GPU at its limit", s?.gpuPower.flatMap { w in s?.gpuPowerLimit.map { String(format: "%.0f%%", w / max($0, 1) * 100) } }),
                        ("Battery", s?.battery.map { "\(PageFormat.percent($0))\(s?.charging == true ? ", charging" : "")" }),
                        ("Battery rate", s?.batteryRate.map { String(format: "%+.1f W", $0) }),
                        ("Plugged in", s?.onAC.map { $0 ? "Yes" : "No" }),
                    ], palette: p)
                }
                .frame(width: 330)
            }
            if let power = s?.power {
                SessionCard(title: "Where it goes", symbol: "chart.bar.fill", tint: p.warm,
                            trailing: power.isEstimate ? "Total \(PowerFormat.watts(power.total)), part estimated" : nil,
                            palette: p) {
                    PowerBreakdownView(power: power, history: h, palette: p, slots: env.slots)
                }
                if power.isEstimate {
                    SessionCard(title: "About the estimates", symbol: "lightbulb", tint: p.primary, palette: p) {
                        Text("The CPU and graphics card measure themselves. Memory, drives, fans, the board and the power supply's own loss use typical figures for this PC's parts, so the total is close but not exact, and monitors aren't included. For a true reading from the wall, run HWiNFO with “Shared Memory Support” on a power supply that reports to it (Corsair HXi and AXi, for example), or use a smart plug.")
                            .font(.system(size: 13)).foregroundStyle(p.muted)
                    }
                }
            }
        }
    }

    private func energyItems(_ s: PCStats?, _ h: PCHistory, _ hours: Double) -> [SummaryRow.Item] {
        var items: [SummaryRow.Item] = []
        if let e = s?.energy {
            let energy = PowerFormat.energy(e.wh)
            let span = max(Date().timeIntervalSince1970 - e.since, 1)
            items.append(.init(label: PowerFormat.sinceShort(e), value: "\(energy.0) \(energy.1)", estimate: e.est == true,
                               detail: PowerFormat.since(e)))
            items.append(.init(label: "Average since", value: PowerFormat.watts(e.wh / (span / 3600)), estimate: e.est == true))
            if let peak = e.peak { items.append(.init(label: "Highest since", value: PowerFormat.watts(peak))) }
            items.append(.init(label: "On for", value: GameFormat.duration(span)))
        }
        if h.energy > 0, s?.energy == nil {
            let session = PowerFormat.energy(h.energy)
            items.append(.init(label: "This session", value: "\(session.0) \(session.1)", estimate: s?.power?.isEstimate == true))
        }
        if s?.energy == nil, hours > 0.002 {
            items.append(.init(label: "Average this session", value: PowerFormat.watts(h.energy / hours)))
        }
        return items
    }
}

/// A row of headline figures in boxes, like a game's stats.
struct SummaryRow: View {
    struct Item: Identifiable {
        let label: String
        let value: String
        var estimate = false
        /// A smaller line under the value, such as which sensor it is.
        var detail: String?
        var id: String { label }
    }

    let palette: SessionPalette
    var title: String? = "This session"
    let items: [Item]

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title.uppercased()).font(.system(size: 10.5, weight: .semibold)).tracking(1.1)
                    .foregroundStyle(palette.muted)
            }
            HStack(alignment: .top, spacing: 12) {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.label).font(.system(size: 11)).foregroundStyle(palette.muted).lineLimit(1)
                            .minimumScaleFactor(0.85)
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(item.value).font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit())
                                .lineLimit(1).minimumScaleFactor(0.6)
                            if item.estimate { EstimateMark(palette: palette) }
                        }
                        if let detail = item.detail {
                            Text(detail).font(.system(size: 10.5)).foregroundStyle(palette.muted).lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.06)))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
                }
            }
            }
        }
    }
}

// MARK: - Sensors

private struct SensorsPage: View {
    let env: PageEnv
    @State private var picked: Set<String>?
    @State private var pickedFans: Set<String> = []

    private struct SensorGroup: Identifiable {
        let id: String
        let symbol: String
        let sensors: [PCSensor]
    }

    var body: some View {
        let link = env.link, p = env.palette
        let s = link.stats, h = link.history
        let temps = sensors(s)
        let fans = s?.fans ?? []
        let chosen = picked ?? Set(defaults(temps))
        SessionPageHeader(symbol: "thermometer.medium", title: "Temperatures and fans",
                   subtitle: "\(temps.count) temperatures, \(fans.count) fans. Click a row to add it to the graph.",
                   tint: p.warm, value: temps.map(\.v).max().map(PageFormat.temp), palette: p)
        SummaryRow(palette: p, items: sensorSummary(temps, fans, h))
        if !temps.isEmpty {
            SessionCard(title: "Temperatures", symbol: "waveform.path.ecg", tint: p.warm, palette: p) {
                env.chart(temps.filter { chosen.contains($0.n) }.enumerated().map { i, t in
                    ChartSeries(id: t.n, name: t.n, values: history(t.n, h).values, tint: env.tint(i))
                }, format: PageFormat.temp, fill: false)
                .frame(height: 230)
            }
        }
        if !pickedFans.isEmpty {
            SessionCard(title: "Fans", symbol: "fan", tint: p.cool, palette: p) {
                env.chart(fans.filter { pickedFans.contains($0.n) }.enumerated().map { i, f in
                    ChartSeries(id: f.n, name: f.n, values: (h.fans[f.n]?.values ?? []), tint: env.tint(i + 3))
                }, format: { SensorFormat.value($0, fan: true) }, fill: false)
                .frame(height: 180)
            }
        }
        ForEach(groups(temps)) { group in
            SessionCard(title: group.id, symbol: group.symbol, tint: p.warm, palette: p) {
                VStack(spacing: 0) {
                    ForEach(group.sensors) { t in
                        row(t, fan: false, on: chosen.contains(t.n), history: history(t.n, h), range: h.ranges[t.n]) {
                            var next = chosen
                            if next.contains(t.n) { next.remove(t.n) } else { next.insert(t.n) }
                            picked = next
                        }
                    }
                }
            }
        }
        if !fans.isEmpty {
            SessionCard(title: "Fans", symbol: "fan", tint: p.cool, palette: p) {
                VStack(spacing: 0) {
                    ForEach(fans) { f in
                        row(f, fan: true, on: pickedFans.contains(f.n), history: h.fans[f.n] ?? MetricHistory(capacity: 2),
                            range: h.ranges[f.n]) {
                            if pickedFans.contains(f.n) { pickedFans.remove(f.n) } else { pickedFans.insert(f.n) }
                        }
                    }
                }
            }
        }
        if s?.temps == nil {
            SessionCard(title: "More sensors", symbol: "lightbulb", tint: p.primary, palette: p) {
                Text("Windows only tells Halcyon Link about a few temperatures. For every sensor on the board, the drives and the fans, run HWiNFO on the PC with “Shared Memory Support” turned on in its settings.")
                    .font(.system(size: 13)).foregroundStyle(p.muted)
            }
        }
    }

    private func sensorSummary(_ temps: [PCSensor], _ fans: [PCSensor], _ h: PCHistory) -> [SummaryRow.Item] {
        guard !temps.isEmpty else { return [] }
        var items: [SummaryRow.Item] = []
        if let hot = temps.max(by: { $0.v < $1.v }) {
            items.append(.init(label: "Hottest now", value: PageFormat.temp(hot.v), detail: hot.n))
        }
        let peaks = temps.compactMap { t in h.ranges[t.n].map { (t.n, $0.high) } }
        if let top = peaks.max(by: { $0.1 < $1.1 }) {
            items.append(.init(label: "Hottest this session", value: PageFormat.temp(top.1), detail: top.0))
        }
        items.append(.init(label: "At 80 °C or more now", value: "\(temps.filter { $0.v >= 80 }.count)"))
        if let fastest = fans.max(by: { $0.v < $1.v }) {
            items.append(.init(label: "Fastest fan", value: SensorFormat.value(fastest.v, fan: true), detail: fastest.n))
        }
        return items
    }

    /// The PC's sensors, or the basics when it has no list.
    private func sensors(_ s: PCStats?) -> [PCSensor] {
        if let list = s?.temps, !list.isEmpty { return list }
        return [("CPU", "c", s?.cpuTemp), ("GPU", "g", s?.gpuTemp), ("System", "b", s?.sysTemp)].compactMap { n, k, v in
            v.map { PCSensor(n: n, k: k, v: $0) }
        }
    }

    private func history(_ name: String, _ h: PCHistory) -> MetricHistory {
        if let x = h.temps[name] { return x }
        switch name {
        case "CPU": return h.cpuTemp
        case "GPU": return h.gpuTemp
        default: return MetricHistory(capacity: 2)
        }
    }

    /// The first CPU and GPU sensors.
    private func defaults(_ temps: [PCSensor]) -> [String] {
        let firsts = [PCSensor.Kind.cpu, .gpu, .disk].compactMap { k in temps.first { $0.kind == k }?.n }
        return firsts.isEmpty ? temps.prefix(2).map(\.n) : firsts
    }

    private func groups(_ temps: [PCSensor]) -> [SensorGroup] {
        let order: [(PCSensor.Kind, String, String)] = [(.cpu, "Processor", "cpu"), (.gpu, "Graphics", "rectangle.3.group"),
                                                        (.disk, "Drives", "internaldrive"), (.board, "Motherboard", "square.stack.3d.up"),
                                                        (.other, "Other", "thermometer.medium")]
        return order.compactMap { kind, title, symbol in
            let list = temps.filter { $0.kind == kind }
            return list.isEmpty ? nil : SensorGroup(id: title, symbol: symbol, sensors: list)
        }
    }

    private func row(_ x: PCSensor, fan: Bool, on: Bool, history: MetricHistory, range: PCHistory.Range?,
                     toggle: @escaping () -> Void) -> some View {
        let p = env.palette
        let tint = fan ? p.cool : temperatureColor(x.v)
        return Button(action: toggle) {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(on ? p.primary : p.muted.opacity(0.6))
                Text(x.n).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                SessionSparkline(values: history.values, tint: tint, slots: env.slots).frame(width: 150, height: 22)
                Text(range.map { SensorFormat.value($0.low, fan: fan) } ?? "--")
                    .foregroundStyle(p.muted).frame(width: 74, alignment: .trailing)
                Text(range.map { SensorFormat.value($0.high, fan: fan) } ?? "--")
                    .foregroundStyle(p.muted).frame(width: 74, alignment: .trailing)
                Text(SensorFormat.value(x.v, fan: fan))
                    .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(fan ? p.text : tint)
                    .frame(width: 82, alignment: .trailing)
            }
            .font(.system(size: 13).monospacedDigit())
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1) }
        .help(on ? "Take it off the graph" : "Add it to the graph (lowest and highest this session on the left)")
    }
}

// MARK: - Game

private struct GamePage: View {
    let env: PageEnv

    var body: some View {
        let link = env.link, p = env.palette
        let g = link.game, h = link.history
        if !env.settings.gameStats {
            SessionPageHeader(symbol: "gamecontroller.fill", title: "Game", tint: p.tertiary, palette: p)
            SessionCard(title: "Frame rate counter", symbol: "gamecontroller", tint: p.tertiary, palette: p) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("The PC counts the frames of the game in front only while this is on.")
                        .font(.system(size: 13)).foregroundStyle(p.muted)
                    Button("Turn on") { PCSessionStore.shared.settings.gameStats = true }
                        .buttonStyle(.borderedProminent)
                }
            }
        } else if let g, g.isPlaying {
            SessionPageHeader(symbol: "gamecontroller.fill", title: g.name ?? "Game",
                       subtitle: [g.api, g.exe].compactMap { $0 }.joined(separator: "  ·  "),
                       tint: p.tertiary, value: g.fps.map { String(format: "%.0f", $0) }, unit: "FPS", palette: p)
            HStack(spacing: 12) {
                stat("Playing for") { SessionClock(since: g.since, palette: p, size: 22) }
                stat("Average", GameFormat.fps(g.avg))
                stat("1% low", GameFormat.fps(g.low1))
                stat("0.1% low", GameFormat.fps(g.low01))
                stat("Frame time", GameFormat.ms(g.ft))
                stat("Longest frame", GameFormat.ms(g.ftMax))
                stat("Stutters", g.stutters.map { "\($0)" } ?? "--")
            }
            SessionCard(title: "Frames per second", symbol: "waveform.path.ecg", tint: p.tertiary,
                        trailing: "Last minute for the lows", palette: p) {
                env.chart([ChartSeries(id: "fps", name: "FPS", values: h.fps.values, tint: p.tertiary),
                           ChartSeries(id: "low", name: "1% low", values: h.low1.values, tint: p.warm, dashed: true)],
                          format: PageFormat.fps)
                    .frame(height: 250)
            }
            HStack(alignment: .top, spacing: 16) {
                SessionCard(title: "Longest frame each update", symbol: "timer", tint: p.warm,
                            trailing: "Spikes are stutters", palette: p) {
                    env.chart([ChartSeries(id: "ft", name: "Longest frame", values: h.frameMax.values, tint: p.warm)],
                              format: PageFormat.ms)
                        .frame(height: 150)
                }
                SessionCard(title: "The PC meanwhile", symbol: "cpu", tint: p.primary, palette: p) {
                    env.chart([ChartSeries(id: "cpu", name: "CPU", values: h.cpu.values, tint: p.primary),
                               ChartSeries(id: "gpu", name: "GPU", values: h.gpu.values, tint: p.secondary)],
                              max: 1, format: PageFormat.percent, fill: false)
                        .frame(height: 150)
                }
            }
            if let last = g.last {
                lastCard(last)
            }
        } else {
            SessionPageHeader(symbol: "gamecontroller.fill", title: "Game", subtitle: "Frame rate, lows and session time of the game in front",
                       tint: p.tertiary, palette: p)
            SessionCard(title: "Right now", symbol: "gamecontroller", tint: p.tertiary, palette: p) {
                GameStateNote(game: g, palette: p)
            }
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        stat(label) {
            Text(value).font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit())
        }
    }

    private func stat<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 11)).foregroundStyle(env.palette.muted)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
    }

    private func lastCard(_ last: PCGame.Last) -> some View {
        let p = env.palette
        var parts: [String] = []
        if let a = last.avg { parts.append(String(format: "%.0f FPS average", a)) }
        if let l = last.low1 { parts.append(String(format: "%.0f 1%% low", l)) }
        if let s = last.since, let u = last.until, u > s { parts.append(GameFormat.duration(u - s)) }
        return SessionCard(title: "Played before", symbol: "clock.arrow.circlepath", tint: p.tertiary, palette: p) {
            VStack(alignment: .leading, spacing: 3) {
                Text(last.name).font(.system(size: 14, weight: .semibold))
                Text(parts.joined(separator: "  ·  ")).font(.system(size: 12.5).monospacedDigit()).foregroundStyle(p.muted)
            }
        }
    }
}

// MARK: - Processes

private struct ProcessesPage: View {
    enum Sort { case name, cpu, memory, gpu }
    let env: PageEnv
    @State private var sort = Sort.cpu
    @State private var open: String?

    static func display(_ name: String) -> String { name.hasSuffix(".exe") ? String(name.dropLast(4)) : name }

    var body: some View {
        let link = env.link, p = env.palette
        let list = sorted(link.processes)
        SessionPageHeader(symbol: "list.bullet", title: "Processes",
                   subtitle: link.stats?.processes.map { "\($0) running. The busiest come from the PC; click one for its history." },
                   tint: p.primary, palette: p)
        SessionCard(title: "Programs", symbol: "list.bullet", tint: p.primary, palette: p) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    header("Name", .name).frame(maxWidth: .infinity, alignment: .leading)
                    header("CPU", .cpu).frame(width: 90, alignment: .trailing)
                    header("Memory", .memory).frame(width: 100, alignment: .trailing)
                    header("GPU", .gpu).frame(width: 80, alignment: .trailing)
                }
                .padding(.bottom, 6)
                ForEach(list) { proc in
                    let expanded = (open ?? PCSessionStore.shared.focus) == proc.name
                    VStack(spacing: 0) {
                        Button {
                            open = expanded ? "" : proc.name
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 9.5, weight: .bold)).foregroundStyle(p.muted).frame(width: 12)
                                Text(Self.display(proc.name)).lineLimit(1)
                                Text("\(proc.pid)").font(.system(size: 11).monospacedDigit()).foregroundStyle(p.muted)
                                Spacer(minLength: 6)
                                Text(LinkFormat.percent(proc.cpu)).frame(width: 90, alignment: .trailing)
                                Text(LinkFormat.bytes(proc.mem)).frame(width: 100, alignment: .trailing)
                                Text(proc.gpu.map { LinkFormat.percent($0) } ?? "--").frame(width: 80, alignment: .trailing)
                            }
                            .font(.system(size: 13).monospacedDigit())
                            .frame(height: 30)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if expanded, let h = link.history.processes[proc.name] {
                            HStack(spacing: 14) {
                                env.chart([ChartSeries(id: "cpu", name: "CPU", values: h.cpu.values, tint: p.primary),
                                           ChartSeries(id: "gpu", name: "GPU", values: h.gpu.values, tint: p.secondary)],
                                          format: PageFormat.percent)
                                env.chart([ChartSeries(id: "mem", name: "Memory", values: h.mem.values, tint: p.tertiary)],
                                          format: PageFormat.bytes)
                            }
                            .frame(height: 150)
                            .padding(.vertical, 10)
                            .padding(.leading, 22)
                        }
                    }
                    .background(expanded ? Color.white.opacity(0.04) : Color.clear)
                    .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1) }
                }
            }
        }
    }

    private func header(_ title: String, _ by: Sort) -> some View {
        Button { sort = by } label: {
            HStack(spacing: 3) {
                Text(title)
                if sort == by { Image(systemName: by == .name ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold)) }
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(sort == by ? env.palette.text : env.palette.muted)
        }
        .buttonStyle(.plain)
    }

    private func sorted(_ list: [PCProcess]) -> [PCProcess] {
        switch sort {
        case .name: return list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .cpu: return list.sorted { $0.cpu > $1.cpu }
        case .memory: return list.sorted { $0.mem > $1.mem }
        case .gpu: return list.sorted { ($0.gpu ?? 0) > ($1.gpu ?? 0) }
        }
    }
}

// MARK: - Claude and this PC

private struct ClaudePage: View {
    let env: PageEnv

    var body: some View {
        let p = env.palette
        SessionPageHeader(symbol: "sparkle", title: "Claude on this PC", subtitle: "Token counts only; never what was said",
                   tint: p.warm, palette: p)
        SessionTileView(kind: .claude, size: .large, palette: p, settings: env.settings)
            .frame(height: 300)
        SessionCard(title: "What's counted", symbol: "info.circle", tint: p.warm, palette: p) {
            Text("Claude Code run on the PC: in a terminal, an editor, or the Claude app's Code tab. The PC reads the token counts from Claude Code's own logs every 10 seconds. Chats in the Claude app or on claude.ai, and sessions that run in the cloud, happen elsewhere and aren't counted here.")
                .font(.system(size: 13)).foregroundStyle(p.muted)
        }
        let sessions = (env.link.claude?.sessions ?? []).sorted { ($0.l ?? 0) > ($1.l ?? 0) }.prefix(12)
        if !sessions.isEmpty {
            SessionCard(title: "Recent sessions", symbol: "terminal", tint: p.warm, palette: p) {
                VStack(spacing: 0) {
                    ForEach(Array(sessions)) { s in
                        let tokens = (s.i ?? 0) + (s.o ?? 0) + (s.w5 ?? 0) + (s.w1 ?? 0) + (s.r ?? 0)
                        HStack(spacing: 10) {
                            Text(s.p ?? "Session").lineLimit(1).truncationMode(.head)
                            Spacer(minLength: 8)
                            if let m = s.m { Text(m).foregroundStyle(p.muted).lineLimit(1) }
                            Text(ClaudeTileFormat.compact(tokens)).monospacedDigit().frame(width: 70, alignment: .trailing)
                        }
                        .font(.system(size: 13))
                        .frame(height: 30)
                        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1) }
                    }
                }
            }
        }
    }
}

enum ClaudeTileFormat {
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

private struct SystemPage: View {
    let env: PageEnv

    var body: some View {
        let link = env.link, p = env.palette
        let info = link.info, s = link.stats
        SessionPageHeader(symbol: "pc", title: info?.host ?? "This PC", subtitle: info?.os, tint: p.primary, palette: p)
        HStack(alignment: .top, spacing: 16) {
            SessionCard(title: "Hardware", symbol: "cpu", tint: p.primary, palette: p) {
                StatSheet(rows: [
                    ("Processor", info?.cpu),
                    ("Base speed", LinkFormat.clock(info?.cpuBaseMHz)),
                    ("Cores and threads", info?.physicalCores.map { "\($0) cores, \(info?.cores ?? 0) threads" }),
                    ("Graphics", info?.gpu),
                    ("Graphics memory", info?.vram.map { LinkFormat.bytes($0) }),
                    ("Memory", (s?.ramTotal ?? info?.ram).map { LinkFormat.bytes($0) }),
                    ("Memory kind", [info?.ramType, info?.ramSpeed.map { "\($0) MT/s" }, info?.ramForm]
                        .compactMap { $0 }.joined(separator: " ").nilIfEmpty),
                    ("Up time", LinkFormat.uptime(s?.uptime)?.replacingOccurrences(of: "up ", with: "")),
                ], palette: p)
            }
            SessionCard(title: "Disks", symbol: "internaldrive", tint: p.cool, palette: p) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(info?.disks ?? []) { d in
                        Button { PCSessionStore.shared.open(.disk(d.i)) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(d.model ?? "Disk \(d.i)").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                    Text("Disk \(d.i)  ·  \(d.kind)").font(.system(size: 11.5)).foregroundStyle(p.muted)
                                }
                                Spacer()
                                Text(d.size.map { LinkFormat.bytes($0) } ?? "").monospacedDigit()
                                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(p.muted)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if info?.disks?.isEmpty ?? true {
                        Text("The PC didn't list its disks.").font(.system(size: 13)).foregroundStyle(p.muted)
                    }
                }
            }
        }
        SessionCard(title: "Link", symbol: "lock.fill", tint: p.primary, palette: p) {
            StatSheet(rows: [
                ("Round trip", link.latency.map { String(format: "%.0f ms", $0) }),
                ("From the PC", link.bandwidth.map { LinkFormat.rate($0) }),
                ("Updates", "Every \(env.settings.every) s"),
                ("Security", "End-to-end encrypted, local network only"),
            ], palette: p, columns: 4)
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
