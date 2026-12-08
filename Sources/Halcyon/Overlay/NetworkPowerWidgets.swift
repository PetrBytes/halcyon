import HUDKit
import SwiftUI
import SystemMetrics

/// Download and upload speed, the ping, and the local address.
struct NetworkWidget: HUDWidget {
    static let info = WidgetInfo(
        id: "halcyon.network", title: "Network", symbol: "network",
        summary: "Download and upload speed, the ping time and your local address.",
        features: [
            WidgetFeature("graphs", "Graphs"),
            WidgetFeature("ping", "Ping (one small packet to 1.1.1.1 every 5 seconds)"),
            WidgetFeature("ip", "Local address", on: false),
        ],
        width: 260, defaultPosition: HUDPosition(x: 1, y: 0.4))

    @MainActor static func content(_ context: WidgetContext) -> some View {
        NetworkWidgetView(context: context)
    }
}

private struct NetworkWidgetView: View {
    let context: WidgetContext
    private var network: NetworkMonitor { .shared }

    var body: some View {
        let graphs = context.isOn("graphs")
        let peak = max(network.downloadHistory.peak ?? 0, network.uploadHistory.peak ?? 0, 50_000)
        HUDCard("Network", symbol: "network") {
            if !network.isOnline {
                Text("Offline").foregroundStyle(Palette.warning)
            }
            rateRow("arrow.down", Format.rate(network.downloadRate), tint: Palette.incoming) {
                if graphs { HUDSparkline(network.downloadHistory.values, max: peak, tint: Palette.incoming) }
            }
            rateRow("arrow.up", Format.rate(network.uploadRate), tint: Palette.outgoing) {
                if graphs { HUDSparkline(network.uploadHistory.values, max: peak, tint: Palette.outgoing) }
            }
            if context.isOn("ping") || context.isOn("ip") {
                HStack(spacing: 14) {
                    if context.isOn("ping") {
                        HUDStat("Ping", network.latency.map { "\(Int($0.rounded())) ms" } ?? "–",
                                tint: network.latency.map(latencyColor))
                    }
                    if context.isOn("ip") {
                        HUDStat("IP", network.localAddress ?? "–")
                    }
                }
            }
        } accessory: {
            if let name = network.interfaceName { Text(name) }
        }
        .task(id: context.isOn("ping")) {
            network.pingEnabled = context.isOn("ping")
            await NetworkMonitor.shared.demand()
        }
    }

    private func rateRow<Graph: View>(_ symbol: String, _ value: String, tint: Color,
                                      @ViewBuilder graph: () -> Graph) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(tint).frame(width: 14)
            Text(value).fontWeight(.semibold).monospacedDigit().frame(width: 84, alignment: .leading)
            graph().frame(maxWidth: .infinity)
        }
        .frame(height: 22)
    }

    private func latencyColor(_ ms: Double) -> Color {
        ms < 60 ? Palette.good : ms < 150 ? Palette.caution : Palette.warning
    }
}

/// Battery charge, time left, watts and health.
struct PowerWidget: HUDWidget {
    static let info = WidgetInfo(
        id: "halcyon.power", title: "Battery and Power", symbol: "battery.75percent",
        summary: "Charge, time left, how many watts go in or out, and the battery's health.",
        features: [
            WidgetFeature("watts", "Watts"),
            WidgetFeature("health", "Health, cycles and temperature"),
        ],
        width: 260, defaultPosition: HUDPosition(x: 0, y: 0.4))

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
            } else if info.hasBattery {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(info.percent.map { "\($0)%" } ?? "–")
                        .font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                    Text(timeLeft(info)).foregroundStyle(.secondary)
                }
                HUDMeter(Double(info.percent ?? 0) / 100, tint: meterColor(info))
                if context.isOn("watts"), let watts = wattsLine(info) {
                    Text(watts).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                }
                if context.isOn("health") {
                    HStack(spacing: 14) {
                        if let health = info.healthPercent { HUDStat("Health", "\(health)%", tint: health < 80 ? Palette.warning : nil) }
                        if let cycles = info.cycleCount { HUDStat("Cycles", "\(cycles)") }
                        if let t = info.temperature { HUDStat("Temp", Format.temp(t)) }
                    }
                }
            } else {
                Text("This Mac has no battery.").foregroundStyle(.secondary)
                if let watts = info.systemWatts {
                    HUDStat("Drawing", String(format: "%.1f W", watts))
                }
            }
        } accessory: {
            if info.hasBattery {
                Text(info.isCharging ? "Charging" : info.isPluggedIn ? "Plugged in" : "On battery")
            }
        }
        .task { await PowerMonitor.shared.demand() }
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

    private func wattsLine(_ info: PowerInfo) -> String? {
        var parts: [String] = []
        if let w = info.batteryWatts, abs(w) >= 0.1 {
            parts.append(w > 0 ? String(format: "Charging at %.1f W", w) : String(format: "Using %.1f W", -w))
        }
        if let system = info.systemWatts, info.isPluggedIn { parts.append(String(format: "Mac draws %.1f W", system)) }
        if let adapter = info.adapterWatts, info.isPluggedIn { parts.append("\(adapter) W adapter") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func meterColor(_ info: PowerInfo) -> Color {
        if info.isCharging { return Palette.good }
        let p = info.percent ?? 100
        return p <= 10 ? Palette.critical : p <= 20 ? Palette.warning : .cyan
    }
}
