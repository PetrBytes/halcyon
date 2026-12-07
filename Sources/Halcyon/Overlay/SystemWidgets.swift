import AppKit
import HUDKit
import SwiftUI
import SystemMetrics
import UniformTypeIdentifiers

/// CPU, GPU, memory and temperatures. Each monitor samples only while its feature is on and
/// the widget is on screen.
struct SystemWidget: HUDWidget {
    static let info = WidgetInfo(
        id: "halcyon.system", title: "System", symbol: "cpu",
        summary: "CPU, GPU and memory use with graphs, and temperatures.",
        features: [
            WidgetFeature("cpu", "CPU usage"),
            WidgetFeature("gpu", "GPU usage"),
            WidgetFeature("memory", "Memory use"),
            WidgetFeature("graphs", "Graphs"),
            WidgetFeature("cores", "Per-core bars", on: false),
            WidgetFeature("temps", "CPU and GPU temperatures"),
        ],
        width: 260, enabledByDefault: true, defaultPosition: .topRight)

    @MainActor static func content(_ context: WidgetContext) -> some View {
        SystemWidgetView(context: context)
    }
}

private struct SystemWidgetView: View {
    let context: WidgetContext
    @EnvironmentObject private var model: AppModel
    private var cpu: CPUMonitor { .shared }
    private var gpu: GPUMonitor { .shared }
    private var memory: MemoryMonitor { .shared }

    var body: some View {
        let graphs = context.isOn("graphs")
        HUDCard("System", symbol: "cpu") {
            if context.isOn("cpu") {
                MetricRow(label: "CPU", value: HUDFormat.percent(cpu.usage)) {
                    if graphs { HUDSparkline(cpu.history.values, tint: .cyan) } else { HUDMeter(cpu.usage, tint: .cyan) }
                }
            }
            if context.isOn("cores"), !cpu.cores.isEmpty {
                CoreBars(cores: cpu.cores)
            }
            if context.isOn("gpu") {
                MetricRow(label: "GPU", value: gpu.usage.map { HUDFormat.percent($0) } ?? "–") {
                    if graphs { HUDSparkline(gpu.history.values, tint: .purple) } else { HUDMeter(gpu.usage ?? 0, tint: .purple) }
                }
            }
            if context.isOn("memory") {
                MetricRow(label: "Memory", value: HUDFormat.percent(memory.usedFraction)) {
                    HUDMeter(memory.usedFraction, tint: pressureColor)
                }
                .help("\(HUDFormat.bytes(memory.used)) of \(HUDFormat.bytes(memory.total)) used")
            }
            if context.isOn("temps") {
                HStack(spacing: 6) {
                    HUDStat("CPU", Format.temp(model.sensor(id: "virtual.cpu.max")?.celsius))
                    HUDStat("GPU", Format.temp(model.sensor(id: "virtual.gpu.max")?.celsius))
                }
                .padding(.top, 2)
            }
        } accessory: {
            if context.isOn("memory"), memory.pressure != .normal {
                Text(memory.pressure == .critical ? "Memory critical" : "Memory pressure")
                    .foregroundStyle(pressureColor)
            }
        }
        // One task per monitor, restarted when its feature flips, so switched-off parts cost nothing.
        .task(id: context.isOn("cpu") || context.isOn("cores")) {
            if context.isOn("cpu") || context.isOn("cores") { await CPUMonitor.shared.demand() }
        }
        .task(id: context.isOn("gpu")) {
            if context.isOn("gpu") { await GPUMonitor.shared.demand() }
        }
        .task(id: context.isOn("memory")) {
            if context.isOn("memory") { await MemoryMonitor.shared.demand() }
        }
    }

    private var pressureColor: Color {
        switch memory.pressure {
        case .normal: return .green
        case .warning: return .yellow
        case .critical: return .red
        }
    }
}

private struct MetricRow<Graph: View>: View {
    let label: String
    let value: String
    @ViewBuilder let graph: Graph

    var body: some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(.secondary).frame(width: 54, alignment: .leading)
            Text(value).fontWeight(.semibold).monospacedDigit().frame(width: 42, alignment: .trailing)
            graph.frame(maxWidth: .infinity)
        }
        .frame(height: 24)
    }
}

/// Tiny vertical bars, one per core; efficiency cores are drawn lighter.
private struct CoreBars: View {
    let cores: [CoreUsage]

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(cores) { core in
                GeometryReader { geo in
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 1.5).fill(Color.primary.opacity(0.10))
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(core.kind == .efficiency ? Color.mint.opacity(0.8) : Color.cyan)
                            .frame(height: max(1.5, geo.size.height * min(max(core.usage, 0), 1)))
                    }
                }
            }
        }
        .frame(height: 18)
        .animation(.easeOut(duration: 0.4), value: cores)
    }
}

/// The busiest processes. In the app window (not the click-through HUD) rows have a Quit menu.
struct ProcessesWidget: HUDWidget {
    static let info = WidgetInfo(
        id: "halcyon.processes", title: "Top Processes", symbol: "list.bullet.rectangle",
        summary: "The apps and processes using the most CPU or memory.",
        features: [
            WidgetFeature("icons", "App icons"),
            WidgetFeature("cpu", "CPU column"),
            WidgetFeature("memory", "Memory column"),
        ],
        width: 290, enabledByDefault: true, defaultPosition: .bottomLeft)

    @MainActor static func content(_ context: WidgetContext) -> some View {
        ProcessesWidgetView(context: context)
    }

    @MainActor static func settings(_ context: WidgetContext) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Sort by", selection: context.binding("sort", default: "cpu")) {
                Text("CPU").tag("cpu")
                Text("Memory").tag("memory")
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 260)
            Picker("Rows", selection: context.binding("count", default: "5")) {
                ForEach(["3", "5", "8", "12"], id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 260)
        }
    }
}

private struct ProcessesWidgetView: View {
    let context: WidgetContext
    private var monitor: ProcessMonitor { .shared }

    var body: some View {
        let sort: ProcessMonitor.Sort = context.option("sort") == "memory" ? .memory : .cpu
        let count = Int(context.option("count") ?? "5") ?? 5
        HUDCard("Top processes", symbol: "list.bullet") {
            let rows = monitor.top(count, by: sort)
            if rows.isEmpty {
                Text("Reading processes…").foregroundStyle(.secondary)
            }
            ForEach(rows) { process in
                HStack(spacing: 8) {
                    if context.isOn("icons") {
                        Image(nsImage: ProcessIcons.icon(for: process))
                            .resizable()
                            .frame(width: 16, height: 16)
                    }
                    Text(process.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    if context.isOn("cpu") {
                        Text(HUDFormat.percent(process.cpu, decimals: 1))
                            .monospacedDigit()
                            .foregroundStyle(process.cpu > 0.5 ? Color.orange : Color.secondary)
                            .frame(width: 54, alignment: .trailing)
                    }
                    if context.isOn("memory") {
                        Text(HUDFormat.bytes(process.memory))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 62, alignment: .trailing)
                    }
                }
                .frame(height: 21)
                .contentShape(Rectangle())
                .contextMenu {
                    if context.isInteractive {
                        Button("Quit \(process.name)") { _ = ProcessActions.quit(process, force: false) }
                        Button("Force Quit \(process.name)") { _ = ProcessActions.quit(process, force: true) }
                    }
                }
            }
        } accessory: {
            Text(sort == .memory ? "by memory" : "by CPU")
        }
        .task { await ProcessMonitor.shared.demand() }
    }
}

/// Number formatting for widgets.
enum HUDFormat {
    /// `fraction` 0...1 (or above 1 for multi-core processes) as a percentage.
    static func percent(_ fraction: Double) -> String {
        percent(fraction, decimals: 0)
    }

    static func percent(_ fraction: Double, decimals: Int) -> String {
        String(format: "%.\(decimals)f%%", fraction * 100)
    }

    static func bytes(_ count: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: count), countStyle: .memory)
    }
}

/// App icons for process rows, cached because icon lookups hit the disk.
@MainActor
enum ProcessIcons {
    private static var cache: [URL: NSImage] = [:]
    private static let generic = NSWorkspace.shared.icon(for: .unixExecutable)

    static func icon(for process: ProcessUsage) -> NSImage {
        guard let url = process.bundleURL else { return generic }
        if let icon = cache[url] { return icon }
        if cache.count > 256 { cache.removeAll() }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        cache[url] = icon
        return icon
    }
}

/// Quitting processes: apps get the polite NSRunningApplication route first.
@MainActor
enum ProcessActions {
    /// False when macOS refused (usually a process owned by another user or the system).
    static func quit(_ process: ProcessUsage, force: Bool) -> Bool {
        if let app = NSRunningApplication(processIdentifier: process.pid) {
            return force ? app.forceTerminate() : app.terminate()
        }
        return ProcessMonitor.terminate(pid: process.pid, force: force)
    }
}
