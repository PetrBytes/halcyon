import AppKit
import FanControlCore
import HUDKit
import SwiftUI
import SystemMetrics
import UniformTypeIdentifiers

/// CPU, GPU, memory and temperatures. Each monitor samples only while its feature is on and
/// the widget is on screen.
struct SystemWidget: HUDWidget {
    static let info = WidgetInfo(
        id: "halcyon.system", title: "System", symbol: "cpu",
        summary: "CPU, GPU and memory use with graphs, temperatures, uptime and USB devices.",
        features: [
            WidgetFeature("cpu", "CPU usage"),
            WidgetFeature("gpu", "GPU usage"),
            WidgetFeature("memory", "Memory use"),
            WidgetFeature("memoryDetails", "Memory pressure, compressed, cached and swap", on: false),
            WidgetFeature("graphs", "Graphs"),
            WidgetFeature("cores", "Per-core bars", on: false),
            WidgetFeature("temps", "CPU and GPU temperatures"),
            WidgetFeature("uptime", "Uptime", on: false),
            WidgetFeature("devices", "Connected USB devices", on: false),
        ],
        width: 260, enabledByDefault: true, defaultPosition: .topRight)

    @MainActor static func content(_ context: WidgetContext) -> some View {
        SystemWidgetView(context: context)
    }
}

private struct SystemWidgetView: View {
    let context: WidgetContext
    private var cpu: CPUMonitor { .shared }
    private var gpu: GPUMonitor { .shared }
    private var memory: MemoryMonitor { .shared }

    var body: some View {
        let graphs = context.isOn("graphs")
        HUDCard("System", symbol: "cpu") {
            if context.isOn("cpu") {
                MetricRow(label: "CPU", value: HUDFormat.percent(cpu.usage)) {
                    if graphs { HUDSparkline(cpu.history.values) } else { HUDMeter(cpu.usage) }
                }
            }
            if context.isOn("cores"), !cpu.cores.isEmpty {
                CoreBars(cores: cpu.cores)
            }
            if context.isOn("gpu") {
                MetricRow(label: "GPU", value: gpu.usage.map { HUDFormat.percent($0) } ?? "–") {
                    if graphs { HUDSparkline(gpu.history.values, tint: Palette.gpu) } else { HUDMeter(gpu.usage ?? 0, tint: Palette.gpu) }
                }
            }
            if context.isOn("memory") {
                MetricRow(label: "Memory", value: HUDFormat.percent(memory.usedFraction)) {
                    HUDMeter(memory.usedFraction, tint: pressureColor)
                }
                .help("\(HUDFormat.bytes(memory.used)) of \(HUDFormat.bytes(memory.total)) used")
                if context.isOn("memoryDetails") {
                    MemoryDetails(graph: graphs, pressureColor: pressureColor)
                }
            }
            if context.isOn("temps") {
                HUDTemperatureStats()
            }
            if context.isOn("uptime") || context.isOn("devices") {
                HUDDivider()
                VStack(alignment: .leading, spacing: 4) {
                    if context.isOn("uptime") {
                        // Redrawn with the other live numbers; minutes are all it shows.
                        HUDRow("Up for", Format.duration(SystemInfo.uptime), symbol: "clock")
                    }
                    if context.isOn("devices") { ConnectedDevicesList() }
                }
                .font(.system(size: 12))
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
        .task(id: context.isOn("devices")) {
            if context.isOn("devices") { await DeviceMonitor.shared.demand() }
        }
    }

    private var pressureColor: Color {
        switch memory.pressure {
        case .normal: return Palette.good
        case .warning: return Palette.caution
        case .critical: return Palette.critical
        }
    }
}

/// Memory pressure, what the compressor and the file cache hold, swap, and a graph of use.
private struct MemoryDetails: View {
    let graph: Bool
    let pressureColor: Color
    private var memory: MemoryMonitor { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("Pressure").foregroundStyle(.secondary)
                HUDBadge(pressureName, tint: pressureColor, dot: true)
                Spacer(minLength: 6)
                Text("\(Format.bytes(memory.used, binary: true)) of \(Format.bytes(memory.total, binary: true))")
                    .fontWeight(.semibold).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            }
            HUDRow("Compressed", Format.bytes(memory.compressed, binary: true))
            HUDRow("Cached files", Format.bytes(memory.cached, binary: true))
            HUDRow("Swap used", Format.bytes(memory.swapUsed, binary: true),
                   tint: memory.swapUsed > memory.total / 4 ? Palette.warning : nil)
            if graph {
                HUDLineChart([HUDSeries(memory.history.values, tint: pressureColor)],
                             max: 1, scale: "100%", capacity: memory.history.capacity, height: 30)
            }
        }
        .font(.system(size: 12))
        .padding(.bottom, 2)
    }

    private var pressureName: String {
        switch memory.pressure {
        case .normal: return "Normal"
        case .warning: return "Caution"
        case .critical: return "Critical"
        }
    }
}

/// USB devices plugged in, by name.
private struct ConnectedDevicesList: View {
    private var monitor: DeviceMonitor { .shared }

    var body: some View {
        HUDRow("Connected devices", monitor.hasRead ? "\(monitor.devices.count)" : "–", symbol: "cable.connector")
        ForEach(monitor.devices.prefix(5)) { device in
            Text(device.name).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                .padding(.leading, 21)
        }
        if monitor.devices.count > 5 {
            Text("and \(monitor.devices.count - 5) more").font(.system(size: 11)).foregroundStyle(.tertiary)
                .padding(.leading, 21)
        }
    }
}

/// CPU and GPU temperature tiles. A view of their own, so a fan model update (every second)
/// redraws just these two tiles, not the whole widget.
private struct HUDTemperatureStats: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            HUDStat("CPU", Format.temp(model.sensor(id: SensorCatalog.cpuSensorID)?.celsius))
            HUDStat("GPU", Format.temp(model.sensor(id: "virtual.gpu.max")?.celsius))
        }
        .padding(.top, 2)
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
    @Environment(\.hudAppearance) private var appearance

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(cores) { core in
                RoundedRectangle(cornerRadius: 1.5).fill(Color.primary.opacity(0.10))
                    .overlay(BarFill(fraction: core.usage)
                        .fill(core.kind == .efficiency ? Palette.efficiency.opacity(0.8) : appearance.meter))
            }
        }
        .frame(height: 18)   // not animated: see HUDMeter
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
            LabeledContent("Sort by") {
                PillPicker(options: [("cpu", "CPU", nil), ("memory", "Memory", nil)],
                           selection: context.binding("sort", default: "cpu"))
                    .frame(width: 200)
            }
            LabeledContent("Rows") {
                PillPicker(options: ["3", "5", "8", "12"].map { (value: $0, title: $0, symbol: String?.none) },
                           selection: context.binding("count", default: "5"))
                    .frame(width: 200)
            }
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
                            .foregroundStyle(process.cpu > 0.5 ? Palette.warning : Color.secondary)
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

/// App icons for process rows: the panel's bitmap cache (`AppIconCache`).
@MainActor
enum ProcessIcons {
    static func icon(for process: ProcessUsage) -> NSImage {
        AppIconCache.icon(for: process.bundleURL)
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
