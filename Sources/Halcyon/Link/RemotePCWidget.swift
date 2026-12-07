import HalcyonLink
import SwiftUI

/// Compact live view of the paired PC, for the widget HUD (and anywhere else small).
/// Starts the link only while it is on screen; the HUD drops it when hidden.
struct RemotePCWidgetView: View {
    /// cpu, gpu, memory, network, temps, graphs, volume
    let features: Set<String>
    /// The HUD is click-through; only the app's previews can take clicks.
    var interactive = false
    private var link: LinkSession { .shared }

    static let allFeatures: Set<String> = ["cpu", "gpu", "memory", "network", "temps"]

    var body: some View {
        content
            .task(id: features.contains("volume")) {
                await link.demand(Subscription(stats: true, audio: features.contains("volume")))
            }
    }

    @ViewBuilder private var content: some View {
        if link.activePC == nil {
            Text("Pair your PC in Halcyon (Window › Remote PC).")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        } else if let s = link.stats, link.phase == .connected {
            VStack(alignment: .leading, spacing: 8) {
                if features.contains("cpu") {
                    row("CPU", s.cpu, temp: s.cpuTemp, history: link.history.cpu.values, tint: .blue)
                }
                if features.contains("gpu") {
                    row("GPU", s.gpu, temp: s.gpuTemp, history: link.history.gpu.values, tint: .purple)
                }
                if features.contains("memory"), let used = s.ramUsed, let total = s.ramTotal ?? link.info?.ram, total > 0 {
                    row("RAM", Double(used) / Double(total), detail: "\(LinkFormat.bytes(used)) / \(LinkFormat.bytes(total))",
                        history: link.history.memory.values, tint: .teal)
                }
                if features.contains("network") {
                    HStack(spacing: 12) {
                        Label(LinkFormat.rate(s.netRx), systemImage: "arrow.down").foregroundStyle(.blue)
                        Label(LinkFormat.rate(s.netTx), systemImage: "arrow.up").foregroundStyle(.pink)
                    }
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .labelStyle(.titleAndIcon)
                }
                if features.contains("volume"), let device = link.audio?.devices.first(where: { $0.isDefault == true }) {
                    HStack(spacing: 6) {
                        Image(systemName: device.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        VolumeSlider(value: Binding(get: { device.volume }, set: { link.setDeviceVolume(device.id, $0) }),
                                     muted: device.muted)
                            .allowsHitTesting(interactive)
                    }
                }
            }
        } else {
            HStack(spacing: 6) {
                if case .failed = link.phase {
                    Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange)
                    Text("Can't reach \(link.activePC?.name ?? "the PC")").lineLimit(2)
                } else {
                    ProgressView().controlSize(.mini)
                    Text("Connecting to \(link.activePC?.name ?? "the PC")…").lineLimit(1)
                }
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    private func row(_ title: String, _ value: Double?, temp: Double? = nil, detail: String? = nil,
                     history: [Double], tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).frame(width: 32, alignment: .leading)
                Text(LinkFormat.percent(value)).font(.system(size: 13, weight: .semibold).monospacedDigit())
                Spacer(minLength: 4)
                if features.contains("temps"), let temp {
                    Text(Format.temp(temp)).font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(temperatureColor(temp))
                }
                if let detail {
                    Text(detail).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if features.contains("graphs") {
                PCSparkline(values: history, maxValue: 1, tint: tint, height: 22)
            } else {
                MeterBar(fraction: value ?? 0, tint: tint)
            }
        }
    }
}

#if canImport(HUDKit)
import HUDKit

/// The "PC" widget for the HUD. Register it in HUDSetup:
/// `registry.register(RemotePCWidget.self)`.
struct RemotePCWidget: HUDWidget {
    static let info = WidgetInfo(
        id: "halcyon.link.pc", title: "PC", symbol: "pc",
        summary: "Live stats from your paired Windows PC.",
        features: [WidgetFeature("cpu", "CPU"), WidgetFeature("gpu", "GPU"),
                   WidgetFeature("memory", "Memory"), WidgetFeature("network", "Network"),
                   WidgetFeature("temps", "Temperatures"), WidgetFeature("graphs", "Graphs", on: false),
                   WidgetFeature("volume", "Volume row", on: false)],
        width: 260, enabledByDefault: false, defaultPosition: .bottomRight)

    static func content(_ ctx: WidgetContext) -> some View {
        HUDCard(LinkSession.shared.info?.host ?? LinkSession.shared.activePC?.name ?? "PC", symbol: "pc") {
            if LinkSession.shared.activePC == nil {
                HUDPlaceholder(symbol: "pc", title: "No PC paired",
                               message: "Pair your Windows PC to see its stats here.",
                               actionTitle: "Set Up", action: { WindowRouter.open(RemotePCWindow.sceneID) })
            } else {
                RemotePCWidgetView(features: ctx.enabledFeatures, interactive: ctx.isInteractive)
            }
        }
    }
}
#endif
