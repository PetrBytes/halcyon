import AppKit
import HalcyonLink
import HUDKit
import SwiftUI

/// Window › Remote PC: live stats of a paired Windows PC, its processes and its mixer.
/// Goes full screen like any window (⌃⌘F), and the grid grows to fill it.
struct RemotePCWindow: View {
    static let sceneID = "remote-pc"

    enum Page: String, CaseIterable, Identifiable {
        case overview = "Overview", processes = "Processes", mixer = "Mixer"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .overview: return "gauge.with.dots.needle.33percent"
            case .processes: return "list.bullet.rectangle"
            case .mixer: return "slider.vertical.3"
            }
        }
    }

    @State private var page: Page = .overview
    @State private var showingSetup = false
    private var link: LinkSession { .shared }

    var body: some View {
        VStack(spacing: 0) {
            if link.activePC == nil || showingSetup {
                PairingView(onDone: { showingSetup = false })
            } else {
                header
                Divider().opacity(0.4)
                content
            }
        }
        .frame(minWidth: 720, idealWidth: 1040, minHeight: 520, idealHeight: 720)
        .buttonStyle(.premium)
        .themed()
        .task(id: page) {
            // Stream only what this page shows.
            await link.demand(Subscription(stats: true, procs: page != .mixer,
                                           audio: page == .mixer, levels: page == .mixer))
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            StatusDot(phase: link.phase)
            VStack(alignment: .leading, spacing: 1) {
                Text(link.info?.host ?? link.activePC?.name ?? "PC")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            PillPicker(options: Page.allCases.map { (value: $0, title: $0.rawValue, symbol: Optional($0.symbol)) }, selection: $page)
                .frame(width: 330)
            Spacer(minLength: 12)
            if let ms = link.latency, link.phase == .connected {
                Text(String(format: "%.0f ms", ms)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .help("Round trip to the PC")
            }
            Button {
                PCSessionController.shared.join()
            } label: {
                Label("Join Session", systemImage: "play.rectangle.fill")
            }
            .buttonStyle(.prominentPremium)
            .help("Open the PC's live dashboard, full screen (⌥⌘J)")
            Menu {
                if link.pcs.count > 1 {
                    ForEach(link.pcs) { pc in
                        Button(pc.name) { link.select(pc) }
                    }
                    Divider()
                }
                Button("Pair Another PC…") { showingSetup = true }
                Button("Manage Paired PCs…") { showingSetup = true }
                Divider()
                Button("Join Session") { PCSessionController.shared.join() }
                Button("Enter Full Screen") { NSApp.keyWindow?.toggleFullScreen(nil) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, Theme.pagePadding)
        .padding(.vertical, 12)
    }

    private var subtitle: String {
        switch link.phase {
        case .connected:
            let parts = [link.info?.os, link.info?.cpu, link.info?.gpu, LinkFormat.uptime(link.stats?.uptime)]
            return parts.compactMap { $0 }.joined(separator: " · ")
        case let .connecting(name): return "Connecting to \(name)…"
        case let .failed(message): return message
        case .notPaired: return "Not paired"
        case .idle: return "Idle"
        }
    }

    @ViewBuilder private var content: some View {
        if link.phase == .connected || link.stats != nil {
            switch page {
            case .overview: ScrollView { PCOverview(link: link).padding(Theme.pagePadding) }
            case .processes: PCProcessesView(link: link)
            case .mixer: ScrollView { PCMixerView(link: link).padding(Theme.pagePadding) }
            }
        } else {
            ConnectingView(phase: link.phase, name: link.activePC?.name ?? "your PC")
        }
    }
}

private struct StatusDot: View {
    let phase: LinkSession.Phase
    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .overlay(Circle().strokeBorder(color.opacity(0.35), lineWidth: 3).scaleEffect(1.8))
            .help(phase == .connected ? "Connected, end-to-end encrypted" : "Not connected")
    }
    private var color: Color {
        switch phase {
        case .connected: return Palette.good
        case .connecting: return Palette.caution
        case .failed: return Palette.critical
        default: return .secondary
        }
    }
}

private struct ConnectingView: View {
    let phase: LinkSession.Phase
    let name: String

    var body: some View {
        VStack(spacing: 12) {
            Spacer()
            if case let .failed(message) = phase {
                Image(systemName: "wifi.exclamationmark").font(.system(size: 34)).foregroundStyle(Palette.warning)
                Text(message).multilineTextAlignment(.center).frame(maxWidth: 420)
                Text("Retrying automatically.").font(.caption).foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.large)
                Text("Connecting to \(name)…").foregroundStyle(.secondary)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Overview

struct PCOverview: View {
    let link: LinkSession

    var body: some View {
        let s = link.stats
        let info = link.info
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300, maximum: 640), spacing: Theme.spacing)],
                  alignment: .leading, spacing: Theme.spacing) {
            GaugeCard(title: "CPU", symbol: "cpu",
                      value: s?.cpu ?? 0, tint: .accentColor,
                      details: [s?.cpuTemp.map { Format.temp($0) }, LinkFormat.clock(s?.cpuMHz),
                                LinkFormat.watts(s?.cpuPower)],
                      history: link.history.cpu.values, model: info?.cpu)
            GaugeCard(title: "GPU", symbol: "rectangle.3.group",
                      value: s?.gpu ?? 0, tint: Palette.gpu,
                      details: [s?.gpuTemp.map { Format.temp($0) }, LinkFormat.clock(s?.gpuMHz),
                                LinkFormat.watts(s?.gpuPower),
                                s?.gpuFan.map { String(format: "%.0f%% fan", $0 * 100) }],
                      history: link.history.gpu.values, model: info?.gpu,
                      bar: vramBar(s, info))
            GaugeCard(title: "Memory", symbol: "memorychip",
                      value: memoryFraction(s, info), tint: Palette.memory,
                      details: [memoryText(s, info)],
                      history: link.history.memory.values, model: nil)
            NetworkCard(stats: s, history: link.history)
            if let cores = s?.cores, !cores.isEmpty {
                CoresCard(cores: cores)
            }
            if let drives = s?.drives, !drives.isEmpty || s?.diskRead != nil {
                DisksCard(stats: s, drives: drives)
            }
            TopProcessesCard(processes: link.processes)
        }
    }

    private func memoryFraction(_ s: PCStats?, _ info: PCInfo?) -> Double {
        guard let used = s?.ramUsed, let total = s?.ramTotal ?? info?.ram, total > 0 else { return 0 }
        return Double(used) / Double(total)
    }

    private func memoryText(_ s: PCStats?, _ info: PCInfo?) -> String? {
        guard let used = s?.ramUsed else { return nil }
        return "\(LinkFormat.bytes(used)) of \(LinkFormat.bytes(s?.ramTotal ?? info?.ram))"
    }

    private func vramBar(_ s: PCStats?, _ info: PCInfo?) -> (String, Double)? {
        guard let used = s?.vramUsed, let total = s?.vramTotal ?? info?.vram, total > 0 else { return nil }
        return ("VRAM \(LinkFormat.bytes(used)) of \(LinkFormat.bytes(total))", Double(used) / Double(total))
    }
}

private struct CardTitle: View {
    let title: String
    let symbol: String
    var trailing: String?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Spacer()
            if let trailing {
                Text(trailing).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

private struct GaugeCard: View {
    let title: String
    let symbol: String
    let value: Double
    let tint: Color
    let details: [String?]
    let history: [Double]
    let model: String?
    var bar: (String, Double)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardTitle(title: title, symbol: symbol, trailing: model)
            HStack(spacing: 16) {
                RingGauge(value: value, tint: tint, label: LinkFormat.percent(value))
                    .frame(width: 92, height: 92)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(details.compactMap { $0 }, id: \.self) { d in
                        Text(d).font(.system(size: 14, weight: .medium, design: .rounded).monospacedDigit())
                    }
                    if let bar {
                        Text(bar.0).font(.caption).foregroundStyle(.secondary)
                        MeterBar(fraction: bar.1, tint: tint)
                    }
                }
                Spacer(minLength: 0)
            }
            PCSparkline(values: history, maxValue: 1, tint: tint)
        }
        .card()
    }
}

private struct NetworkCard: View {
    let stats: PCStats?
    let history: PCHistory

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardTitle(title: "Network", symbol: "network")
            HStack(spacing: 22) {
                rate("Download", stats?.netRx, symbol: "arrow.down", tint: Palette.incoming)
                rate("Upload", stats?.netTx, symbol: "arrow.up", tint: Palette.outgoing)
                Spacer()
            }
            PCSparkline(values: history.netRx.values, second: history.netTx.values, tint: Palette.incoming, secondTint: Palette.outgoing, height: 70)
        }
        .card()
    }

    private func rate(_ title: String, _ value: Double?, symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: symbol).font(.caption).foregroundStyle(tint)
            Text(LinkFormat.rate(value)).font(.system(size: 20, weight: .semibold, design: .rounded).monospacedDigit())
        }
    }
}

private struct CoresCard: View {
    let cores: [Double]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardTitle(title: "Cores", symbol: "square.grid.3x3", trailing: "\(cores.count) threads")
            PCCoreGrid(cores: cores)
        }
        .card()
    }
}

private struct DisksCard: View {
    let stats: PCStats?
    let drives: [PCDrive]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(title: "Disks", symbol: "internaldrive",
                      trailing: "R \(LinkFormat.rate(stats?.diskRead))  W \(LinkFormat.rate(stats?.diskWrite))")
            ForEach(drives) { d in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(d.name).font(.callout.weight(.medium))
                        Spacer()
                        Text("\(LinkFormat.bytes(d.total - min(d.used, d.total))) free of \(LinkFormat.bytes(d.total))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    MeterBar(fraction: d.total > 0 ? Double(d.used) / Double(d.total) : 0,
                             tint: d.total > 0 && Double(d.used) / Double(d.total) > 0.9 ? Palette.warning : Color.accentColor)
                }
            }
        }
        .card()
    }
}

private struct TopProcessesCard: View {
    let processes: [PCProcess]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CardTitle(title: "Top Processes", symbol: "list.bullet")
            let top = processes.sorted { $0.cpu > $1.cpu }.prefix(7)
            if top.isEmpty {
                Text("Waiting for data…").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(Array(top)) { p in
                HStack {
                    Text(p.name).lineLimit(1)
                    Spacer()
                    Text(LinkFormat.percent(p.cpu)).monospacedDigit().foregroundStyle(.secondary).frame(width: 50, alignment: .trailing)
                    Text(LinkFormat.bytes(p.mem)).monospacedDigit().foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
                }
                .font(.callout)
            }
        }
        .card()
    }
}

// MARK: - Processes

struct PCProcessesView: View {
    let link: LinkSession
    @State private var sortByMemory = false
    @State private var filter = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                SearchBox(text: $filter, prompt: "Filter").frame(maxWidth: 240)
                Spacer()
                PillPicker(options: [(false, "CPU", nil), (true, "Memory", nil)], selection: $sortByMemory)
                    .frame(width: 180)
            }
            .padding(.horizontal, Theme.pagePadding)
            .padding(.vertical, 10)
            Table(rows) {
                TableColumn("Name") { p in Text(p.name) }
                TableColumn("CPU") { p in Text(LinkFormat.percent(p.cpu)).monospacedDigit() }.width(70)
                TableColumn("Memory") { p in Text(LinkFormat.bytes(p.mem)).monospacedDigit() }.width(90)
                TableColumn("GPU") { p in Text(p.gpu.map { LinkFormat.percent($0) } ?? "–").monospacedDigit() }.width(60)
                TableColumn("PID") { p in Text("\(p.pid)").monospacedDigit().foregroundStyle(.secondary) }.width(70)
            }
            .alternatingRowBackgrounds(.disabled)
            .seeThroughUnderTheme()
            .padding(.vertical, 4)
            .background(CardSurface())
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .padding([.horizontal, .bottom], Theme.pagePadding)
        }
    }

    private var rows: [PCProcess] {
        let list = filter.isEmpty ? link.processes : link.processes.filter { $0.name.localizedCaseInsensitiveContains(filter) }
        return sortByMemory ? list.sorted { $0.mem > $1.mem } : list.sorted { $0.cpu > $1.cpu }
    }
}
