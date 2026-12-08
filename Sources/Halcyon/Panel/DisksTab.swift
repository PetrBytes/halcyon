import AppKit
import HUDKit
import SwiftUI
import SystemMetrics

/// Disks tab: pick a volume, see how full it is, how fast its drive is reading and writing,
/// its SMART health, and eject it.
struct DisksTab: View {
    @AppStorage(PanelKeys.disksActivity) private var showActivity = true
    @AppStorage(PanelKeys.disksHealth) private var showHealth = true
    @AppStorage(PanelKeys.disksTools) private var showTools = true

    var body: some View {
        let disks = DiskMonitor.shared
        VStack(spacing: 8) {
            if disks.volumes.count > 1 { VolumeChooser() }
            if let volume = disks.selected {
                VolumeUsageModule(volume: volume)
                if showActivity { DiskActivityModule() }
                if showHealth { DriveHealthModule() }
                if showTools { DiskToolsModule(volume: volume) }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading disks…").font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 80)
            }
        }
        .sampling(DiskMonitor.shared)
    }
}

/// Horizontal row of volume chips.
struct VolumeChooser: View {
    var body: some View {
        let disks = DiskMonitor.shared
        PanelModule("Select disk", symbol: "square.stack.3d.up") {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(disks.volumes) { volume in
                        let selected = volume.path == disks.selected?.path
                        HStack(spacing: 8) {
                            Image(systemName: volume.isInternal ? "internaldrive" : "externaldrive")
                                .font(.system(size: 15))
                                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(volume.name).font(.callout.weight(.semibold)).lineLimit(1)
                                Text("\(Format.load(volume.usedFraction)) used").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(selected ? Color.accentColor.opacity(0.16) : Theme.panelTileFill))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(selected ? Color.accentColor.opacity(0.5) : .clear, lineWidth: 1))
                        .contentShape(Rectangle())
                        .onTapGesture { disks.select(volume.path) }
                        .accessibilityAddTraits(.isButton)
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }
}

struct VolumeUsageModule: View {
    let volume: VolumeInfo

    var body: some View {
        PanelModule("Disk usage", symbol: "chart.pie") {
            HStack(spacing: 6) {
                Image(systemName: volume.isInternal ? "internaldrive" : "externaldrive").foregroundStyle(.secondary)
                Text(volume.name).font(.callout.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 4)
                if !volume.format.isEmpty { Tag(text: volume.format) }
                Tag(text: volume.isInternal ? "Internal" : "External")
            }
            MeterBar(fraction: volume.usedFraction, tint: loadColor(volume.usedFraction))
            HStack {
                Text("\(Format.load(volume.usedFraction)) used")
                Spacer()
                Text("\(Format.bytes(volume.available)) available")
            }
            .font(.callout.weight(.medium))
            HStack {
                Text("\(Format.bytes(volume.used)) of \(Format.bytes(volume.total))")
                Spacer()
                if volume.purgeable > 0 { Text("\(Format.bytes(volume.purgeable)) purgeable") }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

struct DiskActivityModule: View {
    static let readTint = Palette.incoming
    static let writeTint = Palette.outgoing

    var body: some View {
        let disks = DiskMonitor.shared
        let scale = chartScale(forPeak: max(disks.readHistory.peak ?? 0, disks.writeHistory.peak ?? 0))
        PanelModule("Live activity", symbol: "waveform.path.ecg") {
            HStack(spacing: 0) {
                rate("arrow.down", Self.readTint, disks.readRate, "Read")
                Divider().frame(height: 30)
                rate("arrow.up", Self.writeTint, disks.writeRate, "Write").padding(.leading, 12)
            }
            ChartBox(scale: Format.rate(scale)) {
                DualSparkline(first: disks.readHistory.values.map { $0 / scale },
                              second: disks.writeHistory.values.map { $0 / scale },
                              firstTint: Self.readTint, secondTint: Self.writeTint)
            }
            if let read = disks.bytesReadSinceBoot, let written = disks.bytesWrittenSinceBoot {
                HStack(spacing: 10) {
                    Text("Since startup").foregroundStyle(.secondary)
                    Spacer()
                    Label(Format.bytes(read), systemImage: "arrow.down")
                    Label(Format.bytes(written), systemImage: "arrow.up")
                }
                .font(.caption.monospacedDigit())
            }
        }
    }

    private func rate(_ symbol: String, _ tint: Color, _ value: Double, _ caption: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 0) {
                Text(Format.rate(value)).font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DriveHealthModule: View {
    var body: some View {
        let disks = DiskMonitor.shared
        PanelModule("Drive health", symbol: "heart.text.square") {
            if let h = disks.health {
                VStack(spacing: 3) {
                    HStack {
                        Text("Status").foregroundStyle(.secondary)
                        Spacer()
                        StatusPill(text: h.verified ? "Verified" : "Needs attention", tint: h.verified ? Palette.good : Palette.warning)
                    }
                    .font(.callout)
                    DetailRow(title: "Health", value: Format.load(h.health))
                    if let t = h.temperature { DetailRow(title: "Temperature", value: Format.temp(t)) }
                    DetailRow(title: "Data written", value: Format.bytes(h.bytesWritten))
                    DetailRow(title: "Data read", value: Format.bytes(h.bytesRead))
                    DetailRow(title: "Power cycles", value: Format.count(h.powerCycles))
                    DetailRow(title: "Power-on hours", value: Format.count(h.powerOnHours))
                    if h.mediaErrors > 0 { DetailRow(title: "Media errors", value: Format.count(h.mediaErrors)) }
                }
            } else if disks.healthChecked {
                Text("This drive doesn't report SMART health (only NVMe drives do).")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            }
        }
    }
}

struct DiskToolsModule: View {
    let volume: VolumeInfo
    @State private var ejecting = false
    @State private var message: String?

    var body: some View {
        let ejectable = DiskMonitor.shared.volumes.filter(\.isEjectable)
        PanelModule("Tools", symbol: "wrench.and.screwdriver") {
            HStack(spacing: 6) {
                Button { NSWorkspace.shared.open(volume.url) } label: { Label("Open", systemImage: "folder") }
                if volume.isEjectable {
                    Button { eject([volume]) } label: { Label("Eject", systemImage: "eject") }
                        .disabled(ejecting)
                }
                Button {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.settings.Storage") {
                        NSWorkspace.shared.open(url)
                    }
                } label: { Label("Storage", systemImage: "gearshape") }
            }
            .controlSize(.small)
            if ejectable.count > 1 {
                Button { eject(ejectable) } label: {
                    Label("Eject All External (\(ejectable.count))", systemImage: "eject.fill").frame(maxWidth: .infinity)
                }
                .controlSize(.small)
                .disabled(ejecting)
            } else if ejectable.isEmpty {
                Text("No external disk to eject.").font(.caption).foregroundStyle(.secondary)
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(Palette.warning)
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
            message = failed.isEmpty ? nil
                : "Couldn't eject \(failed.joined(separator: ", ")). Close any files open on it and try again."
            DiskMonitor.shared.refreshVolumes()
        }
    }
}
