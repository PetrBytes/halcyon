import AppKit
import HUDKit
import SwiftUI
import SystemMetrics

/// A disk at a glance: how full it is, what it reads and writes right now, the drive's health,
/// and external disks (with Eject buttons in the app window; the HUD can't be clicked).
struct DiskWidget: HUDWidget {
    static let info = WidgetInfo(
        id: "halcyon.disk", title: "Disk", symbol: "internaldrive",
        summary: "Space used, live read and write speed, drive health and external disks.",
        features: [
            WidgetFeature("usage", "Space used and available"),
            WidgetFeature("activity", "Live read and write speed"),
            WidgetFeature("graph", "Read and write graph"),
            WidgetFeature("session", "Read and written since Halcyon started"),
            WidgetFeature("health", "Drive health (SMART)"),
            WidgetFeature("externals", "External disks"),
        ],
        width: 280, defaultPosition: HUDPosition(x: 1, y: 1))

    @MainActor static func content(_ context: WidgetContext) -> some View {
        DiskWidgetView(context: context)
    }

    @MainActor static func settings(_ context: WidgetContext) -> some View {
        DiskWidgetSettings()
    }
}

/// Which disk the widget shows. The menu bar panel's Disks tab shares the choice.
private struct DiskWidgetSettings: View {
    private var disks: DiskMonitor { .shared }

    var body: some View {
        Picker("Disk", selection: Binding(get: { disks.selected?.path ?? "" },
                                          set: { disks.select($0) })) {
            ForEach(disks.volumes) { volume in Text(volume.name).tag(volume.path) }
        }
        .frame(maxWidth: 260)
        .disabled(disks.volumes.isEmpty)
        .task { await DiskMonitor.shared.demand() }
    }
}

private struct DiskWidgetView: View {
    let context: WidgetContext
    private var disks: DiskMonitor { .shared }

    var body: some View {
        let volume = disks.selected
        HUDCard("Disk", symbol: "internaldrive") {
            if let volume {
                VStack(alignment: .leading, spacing: 8) {
                    if context.isOn("usage") { DiskUsageSection(volume: volume) }
                    if context.isOn("activity") || context.isOn("graph") || context.isOn("session") {
                        if context.isOn("usage") { HUDDivider() }
                        DiskActivitySection(context: context)
                    }
                    if context.isOn("health") {
                        HUDDivider()
                        DiskHealthSection()
                    }
                    if context.isOn("externals") {
                        HUDDivider()
                        ExternalDisksSection(interactive: context.isInteractive)
                    }
                }
            } else {
                Text("Reading disks…").foregroundStyle(.secondary)
            }
        } accessory: {
            if let volume {
                HStack(spacing: 4) {
                    if !volume.format.isEmpty { HUDBadge(volume.format) }
                    HUDBadge(volume.isInternal ? "Internal" : "External")
                }
            }
        }
        .task { await DiskMonitor.shared.demand() }
    }
}

private struct DiskUsageSection: View {
    let volume: VolumeInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(volume.name).fontWeight(.semibold).lineLimit(1)
                Spacer(minLength: 6)
                Text("\(Format.load(volume.usedFraction)) used").fontWeight(.semibold).monospacedDigit()
            }
            HUDMeter(volume.usedFraction, tint: volume.usedFraction > 0.9 ? Palette.warning : nil)
            HStack {
                Text("\(Format.bytes(volume.used)) of \(Format.bytes(volume.total))")
                Spacer(minLength: 6)
                Text("\(Format.bytes(volume.available)) available")
            }
            .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
            if volume.purgeable >= 1_000_000_000 {
                Text("\(Format.bytes(volume.purgeable)) can be freed by macOS")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
            }
        }
    }
}

private struct DiskActivitySection: View {
    let context: WidgetContext
    private var disks: DiskMonitor { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if context.isOn("activity") {
                HStack(spacing: 10) {
                    HUDRateTile("arrow.down", Format.rate(disks.readRate), caption: "Read", tint: Palette.incoming)
                    HUDRateTile("arrow.up", Format.rate(disks.writeRate), caption: "Write", tint: Palette.outgoing)
                }
            }
            if context.isOn("graph") {
                let top = HUDScale.nice(max(disks.readHistory.peak ?? 0, disks.writeHistory.peak ?? 0), floor: 1_000_000)
                HUDLineChart([HUDSeries(disks.readHistory.values, tint: Palette.incoming),
                              HUDSeries(disks.writeHistory.values, tint: Palette.outgoing)],
                             max: top, scale: Format.rate(top), capacity: disks.readHistory.capacity)
            }
            if context.isOn("session"), let read = disks.sessionRead, let written = disks.sessionWritten {
                HUDRow("This session", "↓ \(Format.bytes(read))  ↑ \(Format.bytes(written))")
                    .font(.system(size: 12))
            }
        }
    }
}

private struct DiskHealthSection: View {
    private var disks: DiskMonitor { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HUDSectionTitle("Drive health")
            if let health = disks.health {
                HUDRow("Status", health.verified ? "Verified" : "Failing", tint: health.verified ? Palette.good : Palette.critical)
                HUDRow("Health", Format.load(health.health), tint: health.health < 0.8 ? Palette.warning : nil)
                if let t = health.temperature { HUDRow("Temperature", Format.temp(t)) }
                HUDRow("Total written", Format.bytes(health.bytesWritten))
                HUDRow("Total read", Format.bytes(health.bytesRead))
                HUDRow("Power cycles", Format.count(health.powerCycles))
                HUDRow("Power-on hours", Format.count(health.powerOnHours))
            } else {
                Text(disks.healthChecked ? "This drive doesn't report its health." : "Reading…")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12))
    }
}

/// External disks with Eject buttons where they can be pressed (the app window).
private struct ExternalDisksSection: View {
    let interactive: Bool
    @State private var ejecting = false
    @State private var message: String?
    private var disks: DiskMonitor { .shared }

    var body: some View {
        let ejectable = disks.volumes.filter(\.isEjectable)
        VStack(alignment: .leading, spacing: 4) {
            HUDSectionTitle("External disks")
            if ejectable.isEmpty {
                Text("None plugged in.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ForEach(ejectable) { volume in
                HStack(spacing: 6) {
                    Image(systemName: "externaldrive").font(.system(size: 11)).foregroundStyle(.secondary)
                    Text(volume.name).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(Format.bytes(volume.available) + " free").font(.system(size: 11))
                        .foregroundStyle(.secondary).monospacedDigit()
                    if interactive {
                        Button { eject([volume]) } label: { Image(systemName: "eject") }
                            .buttonStyle(.borderless)
                            .help("Eject \(volume.name)")
                            .disabled(ejecting)
                    }
                }
                .font(.system(size: 12))
            }
            if interactive, ejectable.count > 1 {
                Button("Eject All") { eject(ejectable) }
                    .controlSize(.small)
                    .disabled(ejecting)
            }
            if let message {
                Text(message).font(.system(size: 11)).foregroundStyle(Palette.warning)
            }
        }
    }

    private func eject(_ volumes: [VolumeInfo]) {
        ejecting = true
        message = nil
        let urls = volumes.map(\.url)
        Task {
            // Unmounting blocks until the disk lets go, so it runs off the main thread.
            let failed = await Task.detached(priority: .userInitiated) { () -> [String] in
                urls.compactMap { url -> String? in
                    do {
                        try NSWorkspace.shared.unmountAndEjectDevice(at: url)
                        return nil
                    } catch {
                        return url.lastPathComponent
                    }
                }
            }.value
            ejecting = false
            message = failed.isEmpty ? nil : "Couldn't eject \(failed.joined(separator: ", ")). Close its files and try again."
            DiskMonitor.shared.refreshVolumes()
        }
    }
}
