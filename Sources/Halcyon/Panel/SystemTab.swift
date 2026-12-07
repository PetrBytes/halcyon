import AppKit
import SwiftUI
import SystemMetrics

/// System tab: temperatures, CPU (per core and per app), GPU, memory and uptime.
/// Each part samples its own monitor only while it is shown.
struct SystemTab: View {
    @AppStorage(PanelKeys.systemTemperatures) private var showTemperatures = true
    @AppStorage(PanelKeys.systemGPU) private var showGPU = true
    @AppStorage(PanelKeys.systemMemory) private var showMemory = true
    @AppStorage(PanelKeys.systemUptime) private var showUptime = true

    var body: some View {
        VStack(spacing: 8) {
            if showTemperatures {
                PanelModule("Temperatures", symbol: "thermometer.medium") { TemperatureTiles() }
            }
            PanelModule("Hardware usage", symbol: "gauge.with.dots.needle.33percent") {
                CPUUsageSection()
                if showGPU {
                    Divider().opacity(0.5)
                    GPUUsageSection()
                }
            } accessory: {
                Button {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
                } label: {
                    Image(systemName: "arrow.up.forward.app").font(.system(size: 12))
                }
                .buttonStyle(.plainPremium)
                .help("Open Activity Monitor")
            }
            if showMemory { MemorySection() }
            if showUptime { UptimeRow() }
        }
    }
}

struct CPUUsageSection: View {
    @AppStorage("panel.system.cpuExpanded") private var expanded = false
    @AppStorage(PanelKeys.systemCores) private var showCores = true
    @AppStorage(PanelKeys.systemApps) private var showApps = true

    var body: some View {
        let cpu = CPUMonitor.shared
        VStack(alignment: .leading, spacing: 7) {
            UsageRow(title: "CPU", fraction: cpu.usage, expanded: $expanded)
            ChartBox(scale: "100%") { Sparkline(values: cpu.history.values, tint: .accentColor) }
            if expanded {
                HStack(spacing: 12) {
                    DetailRow(title: "User", value: Format.load(cpu.user))
                    DetailRow(title: "System", value: Format.load(cpu.system))
                }
                if showCores { CoreGrid(cores: cpu.cores) }
                if showApps { TopProcessesList() }
            }
        }
        .sampling(CPUMonitor.shared)
    }
}

/// One bar per core, performance cores and efficiency cores grouped and labelled.
struct CoreGrid: View {
    let cores: [CoreUsage]

    private struct Cluster: Identifiable {
        let id: CoreUsage.Kind
        let cores: [CoreUsage]
    }

    var body: some View {
        let groups = [CoreUsage.Kind.performance, .efficiency, .unknown].compactMap { kind -> Cluster? in
            let members = cores.filter { $0.kind == kind }
            return members.isEmpty ? nil : Cluster(id: kind, cores: members)
        }
        GeometryReader { geo in
            let barSpacing: CGFloat = 3
            let groupGap: CGFloat = 12
            let gaps = CGFloat(max(groups.count - 1, 0)) * groupGap
                + CGFloat(max(cores.count - groups.count, 0)) * barSpacing
            let barWidth = max(2, (geo.size.width - gaps) / CGFloat(max(cores.count, 1)))
            HStack(alignment: .top, spacing: groupGap) {
                ForEach(groups) { group in
                    let width = CGFloat(group.cores.count) * barWidth + CGFloat(group.cores.count - 1) * barSpacing
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: barSpacing) {
                            ForEach(group.cores) { core in
                                CoreBar(usage: core.usage).frame(width: barWidth)
                            }
                        }
                        ViewThatFits(in: .horizontal) {
                            Text(label(group.id, long: true, count: group.cores.count))
                            Text(label(group.id, long: false, count: group.cores.count))
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: width, alignment: .leading)
                    }
                }
            }
        }
        .frame(height: 66)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.panelTileFill))
    }

    private func label(_ kind: CoreUsage.Kind, long: Bool, count: Int) -> String {
        switch kind {
        case .performance: return long ? "Performance ×\(count)" : "P ×\(count)"
        case .efficiency: return long ? "Efficiency ×\(count)" : "E ×\(count)"
        case .unknown: return long ? "Cores ×\(count)" : "×\(count)"
        }
    }
}

struct CoreBar: View {
    let usage: Double
    private let height: CGFloat = 44

    var body: some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.primary.opacity(0.09))
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(loadColor(usage))
                .frame(height: max(2, height * CGFloat(min(max(usage, 0), 1))))
        }
        .frame(height: height)
    }
}

/// The apps and processes using the most CPU right now. Right-click a row to quit it.
struct TopProcessesList: View {
    @AppStorage("panel.system.appsExpanded") private var expanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .frame(width: 10)
                    Text("Apps using CPU").font(.callout.weight(.medium))
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded { ProcessRows() }
        }
    }
}

private struct ProcessRows: View {
    var body: some View {
        let rows = ProcessMonitor.shared.top(12, by: .cpu)
        VStack(alignment: .leading, spacing: 2) {
            if rows.isEmpty {
                Text("Measuring…").font(.caption).foregroundStyle(.secondary).padding(.leading, 16)
            }
            ForEach(rows) { process in ProcessRow(process: process) }
        }
        .sampling(ProcessMonitor.shared)
    }
}

struct ProcessRow: View {
    let process: ProcessUsage

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: AppIconCache.icon(for: process.bundleURL))
                .resizable()
                .frame(width: 16, height: 16)
            Text(process.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Text(Format.processCPU(process.cpu)).monospacedDigit().foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(.leading, 16)
        .padding(.vertical, 1)
        .hoverHighlight(inset: -2)
        .contextMenu {
            Button("Quit \(process.name)") { quit(force: false) }
            Button("Force Quit") { quit(force: true) }
            if let path = process.path {
                Divider()
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: process.bundleURL?.path ?? path)])
                }
            }
        }
        .help("\(process.name), pid \(process.pid). Memory \(Format.bytes(process.memory, binary: true)). Right-click to quit.")
    }

    private func quit(force: Bool) {
        if let app = NSRunningApplication(processIdentifier: process.pid) {
            _ = force ? app.forceTerminate() : app.terminate()
        } else {
            ProcessMonitor.terminate(pid: process.pid, force: force)
        }
    }
}

struct GPUUsageSection: View {
    var body: some View {
        let gpu = GPUMonitor.shared
        VStack(alignment: .leading, spacing: 7) {
            UsageRow(title: "GPU", fraction: gpu.usage)
            if gpu.usage != nil {
                ChartBox(scale: "100%") { Sparkline(values: gpu.history.values, tint: .teal) }
            }
        }
        .sampling(GPUMonitor.shared)
    }
}

struct MemorySection: View {
    @AppStorage("panel.system.memoryExpanded") private var expanded = false

    var body: some View {
        let memory = MemoryMonitor.shared
        let tint = pressureColor(memory.pressure)
        PanelModule("Memory", symbol: "memorychip") {
            Button { expanded.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .frame(width: 10)
                    Text("Pressure").font(.callout.weight(.medium))
                    StatusPill(text: pressureName(memory.pressure), tint: tint)
                    Spacer()
                    Text("\(Format.bytes(memory.used, binary: true)) / \(Format.bytes(memory.total, binary: true))")
                        .font(.callout.weight(.semibold).monospacedDigit())
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                VStack(spacing: 3) {
                    DetailRow(title: "App memory", value: Format.bytes(memory.app, binary: true))
                    DetailRow(title: "Wired", value: Format.bytes(memory.wired, binary: true))
                    DetailRow(title: "Compressed", value: Format.bytes(memory.compressed, binary: true))
                    DetailRow(title: "Cached files", value: Format.bytes(memory.cached, binary: true))
                    DetailRow(title: "Swap used", value: Format.bytes(memory.swapUsed, binary: true))
                }
                .padding(.leading, 18)
            }
            ChartBox(scale: "100%") { Sparkline(values: memory.history.values, tint: tint == .green ? .mint : tint) }
        }
        .sampling(MemoryMonitor.shared)
    }

    private func pressureName(_ p: MemoryPressure) -> String {
        switch p {
        case .normal: return "Normal"
        case .warning: return "Warning"
        case .critical: return "Critical"
        }
    }

    private func pressureColor(_ p: MemoryPressure) -> Color {
        switch p {
        case .normal: return .green
        case .warning: return .yellow
        case .critical: return .red
        }
    }
}

struct UptimeRow: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            HStack(spacing: 8) {
                Image(systemName: "clock").foregroundStyle(.secondary)
                Text("Up for \(Format.duration(SystemInfo.uptime))").font(.callout)
                Spacer()
                Text(SystemInfo.chipName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.panelModuleFill))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
        }
    }
}
