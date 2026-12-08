import AppKit
import HUDKit
import SwiftUI
import SystemMetrics

/// Download and upload speed with a graph, which apps use the network, totals for the session,
/// the ping, the local address and a speed test.
struct NetworkWidget: HUDWidget {
    static let info = WidgetInfo(
        id: "halcyon.network", title: "Network", symbol: "network",
        summary: "Download and upload speed, apps using the network, the ping, your address and a speed test.",
        features: [
            WidgetFeature("graphs", "Graph"),
            WidgetFeature("apps", "Apps using the network (asks macOS's nettop every 6 seconds)", on: false),
            WidgetFeature("session", "Downloaded and uploaded since Halcyon started"),
            WidgetFeature("ping", "Ping (one small packet to 1.1.1.1 every 5 seconds)"),
            WidgetFeature("ip", "Local address", on: false),
            WidgetFeature("speedtest", "Speed test result"),
        ],
        width: 280, defaultPosition: HUDPosition(x: 1, y: 0.4))

    @MainActor static func content(_ context: WidgetContext) -> some View {
        NetworkWidgetView(context: context)
    }
}

private struct NetworkWidgetView: View {
    let context: WidgetContext
    private var network: NetworkMonitor { .shared }

    var body: some View {
        HUDCard("Network", symbol: "network") {
            if !network.isOnline {
                Text("Offline").foregroundStyle(Palette.warning)
            }
            HStack(spacing: 10) {
                HUDRateTile("arrow.down", Format.rate(network.downloadRate), caption: "Download", tint: Palette.incoming)
                HUDRateTile("arrow.up", Format.rate(network.uploadRate), caption: "Upload", tint: Palette.outgoing)
            }
            if context.isOn("graphs") {
                let top = HUDScale.nice(max(network.downloadHistory.peak ?? 0, network.uploadHistory.peak ?? 0),
                                        floor: 100_000)
                HUDLineChart([HUDSeries(network.downloadHistory.values, tint: Palette.incoming),
                              HUDSeries(network.uploadHistory.values, tint: Palette.outgoing)],
                             max: top, scale: Format.rate(top), capacity: network.downloadHistory.capacity)
            }
            if context.isOn("apps") {
                HUDDivider()
                NetworkAppsSection()
            }
            if context.isOn("session") || context.isOn("ping") || context.isOn("ip") {
                HUDDivider()
                VStack(alignment: .leading, spacing: 4) {
                    if context.isOn("session") {
                        HUDRow("This session", "↓ \(Format.bytes(network.sessionReceived))  ↑ \(Format.bytes(network.sessionSent))")
                    }
                    if context.isOn("ping") {
                        HUDRow("Ping", network.latency.map { "\(Int($0.rounded())) ms" } ?? "–",
                               tint: network.latency.map(latencyColor))
                    }
                    if context.isOn("ip") {
                        HUDRow("Local IPv4", network.localAddress.map { address in
                            network.interfaceName.map { "\(address) (\($0))" } ?? address
                        } ?? "–")
                    }
                }
                .font(.system(size: 12))
            }
            if context.isOn("speedtest") {
                SpeedTestSection(interactive: context.isInteractive)
            }
        } accessory: {
            if let name = network.interfaceName { Text(name) }
        }
        .task(id: context.isOn("ping")) {
            network.pingEnabled = context.isOn("ping")
            await NetworkMonitor.shared.demand()
        }
        .task(id: context.isOn("apps")) {
            if context.isOn("apps") { await NetworkAppsMonitor.shared.demand() }
        }
    }

    private func latencyColor(_ ms: Double) -> Color {
        ms < 60 ? Palette.good : ms < 150 ? Palette.caution : Palette.warning
    }
}

/// The busiest apps on the network, from nettop.
private struct NetworkAppsSection: View {
    private var monitor: NetworkAppsMonitor { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HUDSectionTitle("Apps using the network")
            if !monitor.hasMeasured {
                Text("Measuring…").font(.system(size: 12)).foregroundStyle(.secondary)
            } else if monitor.apps.isEmpty {
                Text("No app is using the network now.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ForEach(monitor.apps.prefix(4)) { app in
                let running = NSRunningApplication(processIdentifier: app.pid)
                HStack(spacing: 6) {
                    Image(nsImage: AppIconCache.icon(for: running?.bundleURL))
                        .resizable().frame(width: 14, height: 14)
                    Text(running?.localizedName ?? app.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text("↓ \(Format.rate(app.download))  ↑ \(Format.rate(app.upload))")
                        .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                }
                .font(.system(size: 12))
            }
        }
    }
}

/// The last `networkQuality` result, and in the app window a button to run one.
private struct SpeedTestSection: View {
    let interactive: Bool
    private var test: SpeedTest { .shared }

    var body: some View {
        if interactive || test.result != nil || test.isRunning {
            VStack(alignment: .leading, spacing: 5) {
                HUDDivider()
                if test.isRunning {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Testing your connection, about 20 seconds…").foregroundStyle(.secondary)
                    }
                    .font(.system(size: 12))
                } else if let result = test.result {
                    HUDRow("Speed test", "↓ \(Self.bits(result.download))  ↑ \(Self.bits(result.upload))",
                           caption: result.date.formatted(date: .omitted, time: .shortened)
                               + (result.idleLatency.map { " · \(Int($0.rounded())) ms idle" } ?? ""))
                        .font(.system(size: 12))
                } else if test.failed {
                    Text("The speed test didn't finish. Check the connection and try again.")
                        .font(.system(size: 11)).foregroundStyle(Palette.warning)
                }
                if interactive, !test.isRunning {
                    Button { test.start() } label: { Label("Speed test", systemImage: "gauge.with.dots.needle.67percent") }
                        .controlSize(.small)
                        .help("Measures with macOS's networkQuality and Apple's servers.")
                }
            }
        }
    }

    /// Bits per second as "512 Mbps".
    static func bits(_ value: Double) -> String {
        let units = ["bps", "kbps", "Mbps", "Gbps"]
        var v = max(0, value), i = 0
        while v >= 1000, i < units.count - 1 { v /= 1000; i += 1 }
        return String(format: v < 10 && i > 0 ? "%.1f %@" : "%.0f %@", v, units[i])
    }
}

/// Battery charge with its graph, what the Mac draws, time left, the apps using the most
/// energy, and the battery's health and temperature.
struct PowerWidget: HUDWidget {
    static let info = WidgetInfo(
        id: "halcyon.power", title: "Battery and Power", symbol: "battery.75percent",
        summary: "Charge with a graph, watts in and out, apps using a lot of energy, and the battery's health.",
        features: [
            WidgetFeature("chart", "Charge graph"),
            WidgetFeature("watts", "Watts"),
            WidgetFeature("wattsGraph", "Power graph"),
            WidgetFeature("apps", "Apps using significant energy"),
            WidgetFeature("health", "Health, cycles and temperature"),
        ],
        width: 280, defaultPosition: HUDPosition(x: 0, y: 0.4))

    @MainActor static func content(_ context: WidgetContext) -> some View {
        PowerWidgetView(context: context)
    }
}

private struct PowerWidgetView: View {
    let context: WidgetContext
    private var power: PowerMonitor { .shared }

    var body: some View {
        let info = power.info
        HUDCard(info.hasBattery || !power.hasRead ? "Battery" : "Power", symbol: symbol(info)) {
            if !power.hasRead {
                Text("Reading…").foregroundStyle(.secondary)
            } else {
                if info.hasBattery {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(info.percent.map { "\($0)%" } ?? "–")
                            .font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                        Text(timeLeft(info)).foregroundStyle(.secondary)
                    }
                    HUDMeter(Double(info.percent ?? 0) / 100, tint: meterColor(info))
                    if context.isOn("chart"), power.chargeHistory.count > 1 {
                        HUDLineChart([HUDSeries(power.chargeHistory.values, tint: meterColor(info))],
                                     max: 100, scale: "100%", capacity: power.chargeHistory.capacity, height: 34)
                    }
                } else {
                    Text("This Mac has no battery.").foregroundStyle(.secondary)
                }
                if context.isOn("watts") || context.isOn("wattsGraph") {
                    HUDDivider()
                    PowerDrawSection(info: info, showRows: context.isOn("watts"), showGraph: context.isOn("wattsGraph"))
                }
                if context.isOn("apps") {
                    HUDDivider()
                    EnergyAppsSection()
                }
                if context.isOn("health"), info.hasBattery {
                    HUDDivider()
                    VStack(alignment: .leading, spacing: 4) {
                        if let health = info.healthPercent {
                            HUDRow("Battery health", "\(health)%",
                                   caption: info.cycleCount.map { "\(Format.count($0)) cycles" },
                                   symbol: "heart.fill", tint: health < 80 ? Palette.warning : Palette.good)
                        }
                        if let t = info.temperature {
                            HUDRow("Battery temperature", Format.temp(t), symbol: "thermometer.medium")
                        }
                        if let condition = info.condition, condition != "Normal" {
                            Text(condition).font(.system(size: 11)).foregroundStyle(Palette.warning)
                        }
                    }
                    .font(.system(size: 12))
                }
            }
        } accessory: {
            if info.hasBattery {
                Text(info.isCharging ? "Charging" : info.isPluggedIn ? "Plugged in" : "On battery")
            }
        }
        .task { await PowerMonitor.shared.demand() }
        .task(id: context.isOn("apps")) {
            if context.isOn("apps") { await ProcessMonitor.shared.demand() }
        }
    }

    private func symbol(_ info: PowerInfo) -> String {
        guard info.hasBattery else { return "powerplug" }
        if info.isCharging { return "battery.100percent.bolt" }
        let p = info.percent ?? 100
        return p > 85 ? "battery.100percent" : p > 60 ? "battery.75percent" : p > 35 ? "battery.50percent"
            : p > 12 ? "battery.25percent" : "battery.0percent"
    }

    private func timeLeft(_ info: PowerInfo) -> String {
        guard let minutes = info.minutesLeft else {
            return info.isPluggedIn && !info.isCharging ? "Not charging" : ""
        }
        let text = minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
        return info.isCharging ? "\(text) to full" : "\(text) left"
    }

    private func meterColor(_ info: PowerInfo) -> Color {
        if info.isCharging { return Palette.good }
        let p = info.percent ?? 100
        return p <= 10 ? Palette.critical : p <= 20 ? Palette.warning : Palette.cyan
    }
}

/// What the Mac draws, with a graph, and where the watts come from.
private struct PowerDrawSection: View {
    let info: PowerInfo
    let showRows: Bool
    let showGraph: Bool
    private var power: PowerMonitor { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HUDRow("System", info.drawWatts.map { String(format: "%.1f W", $0) } ?? "–",
                   symbol: "bolt.fill", tint: Palette.outgoing)
            if showGraph, power.drawHistory.count > 1 {
                let top = HUDScale.nice(power.drawHistory.peak ?? 0, floor: 10)
                HUDLineChart([HUDSeries(power.drawHistory.values, tint: Palette.outgoing)],
                             max: top, scale: "\(Int(top)) W", capacity: power.drawHistory.capacity, height: 34)
            }
            if showRows {
                if info.hasBattery, let w = info.batteryWatts, abs(w) >= 0.1 {
                    HUDRow("Battery", String(format: "%.1f W", abs(w)),
                           caption: w > 0 ? "Charging" : "On battery", symbol: "battery.50percent")
                }
                if info.isPluggedIn, let adapter = info.adapterWatts {
                    HUDRow("Power adapter", "\(adapter) W", symbol: "powerplug")
                }
            }
        }
        .font(.system(size: 12))
    }
}

/// Apps drawing the most power, from the kernel's per-process energy counters (Apple silicon).
private struct EnergyAppsSection: View {
    private var processes: ProcessMonitor { .shared }

    var body: some View {
        // "Significant" here: half a watt or more, averaged over the last sample.
        let apps = processes.processes.filter { $0.energy >= 0.5 }
            .sorted { $0.energy > $1.energy }.prefix(4)
        VStack(alignment: .leading, spacing: 4) {
            HUDSectionTitle("Apps using significant energy")
            if processes.processes.isEmpty {
                Text("Measuring…").font(.system(size: 12)).foregroundStyle(.secondary)
            } else if apps.isEmpty {
                Text("No app is using much energy.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ForEach(Array(apps)) { process in
                HStack(spacing: 6) {
                    Image(nsImage: ProcessIcons.icon(for: process)).resizable().frame(width: 14, height: 14)
                    Text(process.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text(String(format: "%.1f W", process.energy))
                        .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                }
                .font(.system(size: 12))
            }
        }
    }
}
