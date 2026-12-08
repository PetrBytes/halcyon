import HalcyonLink
import HUDKit
import SwiftUI

/// The PC's mixer, controlled from the Mac: SteelSeries Sonar channels and ChatMix when
/// Sonar is running, then each output device with the apps playing on it.
///
/// This mirrors the mixer in Halcyon Link on the PC and nothing else. Windows is the source
/// of truth: while linked, changes flow both ways at once; without a link the PC carries on
/// alone, and whatever it has when the link returns is what shows here. The Mac's own
/// per-app mixer (`MixerPanel`) is a different thing and never syncs with the PC.
struct PCMixerView: View {
    let link: LinkSession

    private var pcName: String { link.info?.host ?? link.activePC?.name ?? "your PC" }

    var body: some View {
        if let audio = link.audio {
            VStack(alignment: .leading, spacing: Theme.spacing) {
                Label {
                    Text("This is \(pcName)’s mixer, live from Windows. What you change here changes on the PC, and what changes on the PC shows up here. This Mac’s own sound is separate: Window › Mac Sound Mixer.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "arrow.left.arrow.right").foregroundStyle(.secondary)
                }
                if let sonar = audio.sonar, !sonar.channels.isEmpty {
                    SonarCard(link: link, sonar: sonar)
                }
                ForEach(devices(audio)) { device in
                    DeviceCard(link: link, device: device,
                               sessions: audio.sessions.filter { $0.dev == device.id || ($0.dev == nil && device.isDefault == true) })
                }
            }
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        } else {
            VStack(spacing: 10) {
                if link.phase == .connected {
                    ProgressView()
                    Text("Loading the PC's mixer…").foregroundStyle(.secondary)
                } else {
                    Image(systemName: "wifi.slash").font(.title2).foregroundStyle(.secondary)
                    Text("Not connected to \(pcName)").font(.headline)
                    Text("The PC's mixer keeps working by itself. When the link is back, this shows whatever Windows has.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 240)
        }
    }

    /// Default device first, then devices with something playing, then the rest.
    private func devices(_ audio: PCAudio) -> [PCAudioDevice] {
        audio.devices.sorted { a, b in
            if (a.isDefault ?? false) != (b.isDefault ?? false) { return a.isDefault ?? false }
            let pa = audio.sessions.contains { $0.dev == a.id }, pb = audio.sessions.contains { $0.dev == b.id }
            if pa != pb { return pa }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}

private struct SonarCard: View {
    let link: LinkSession
    let sonar: SonarState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("SteelSeries Sonar", systemImage: "dot.radiowaves.left.and.right").font(.headline)
                Spacer()
                if let mode = sonar.mode { Tag(text: mode == "stream" ? "Streamer" : "Classic") }
            }
            ForEach(sonar.channels) { channel in
                MixerRow(title: channel.title,
                         value: Binding(get: { channel.volume }, set: { link.setSonarVolume(channel.id, $0) }),
                         muted: channel.muted,
                         onToggleMute: { link.toggleSonarMute(channel.id) }) {
                    SymbolTile(symbol: channel.symbol, tint: channel.id == "master" ? .accentColor : Palette.warning)
                }
            }
            if let mix = sonar.chatMix {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("ChatMix").font(.callout.weight(.medium))
                        Spacer()
                        Text(mixLabel(mix)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        Image(systemName: "gamecontroller.fill").foregroundStyle(.secondary)
                        // -1 (game) … +1 (chat), shown on a 0…2 slider.
                        VolumeSlider(value: Binding(get: { mix + 1 }, set: { link.setChatMix($0 - 1) }), maxValue: 2)
                        Image(systemName: "bubble.left.and.bubble.right.fill").foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 4)
            }
        }
        .card()
    }

    private func mixLabel(_ v: Double) -> String {
        if abs(v) < 0.02 { return "Balanced" }
        return v < 0 ? "Game \(Int((-v * 100).rounded()))%" : "Chat \(Int((v * 100).rounded()))%"
    }
}

private struct DeviceCard: View {
    let link: LinkSession
    let device: PCAudioDevice
    let sessions: [PCAudioSession]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MixerRow(title: device.name,
                     subtitle: device.isDefault == true ? "default" : nil,
                     value: Binding(get: { device.volume }, set: { link.setDeviceVolume(device.id, $0) }),
                     level: link.levels?.d?[device.id],
                     muted: device.muted,
                     onToggleMute: { link.toggleDeviceMute(device.id) }) {
                SymbolTile(symbol: symbol(for: device.name))
            }
            .contextMenu {
                if device.isDefault != true {
                    Button("Make Default Output") { link.makeDefaultDevice(device.id) }
                }
            }
            if !sessions.isEmpty {
                Divider().opacity(0.35)
                ForEach(sessions) { session in
                    MixerRow(title: session.name,
                             value: Binding(get: { session.volume }, set: { link.setSessionVolume(session.id, $0) }),
                             level: link.levels?.s?[session.id],
                             muted: session.muted,
                             onToggleMute: { link.toggleSessionMute(session.id) }) {
                        if let image = AppIcons.remoteIcon(session.icon, key: session.id) {
                            Image(nsImage: image).resizable().interpolation(.high)
                        } else {
                            SymbolTile(symbol: "app.dashed", tint: .secondary)
                        }
                    }
                    .padding(.leading, 12)
                }
            }
        }
        .card()
    }

    private func symbol(for name: String) -> String {
        let n = name.lowercased()
        if n.contains("sonar") {
            if n.contains("chat") { return "bubble.left.and.bubble.right.fill" }
            if n.contains("media") { return "music.note" }
            if n.contains("gam") { return "gamecontroller.fill" }
            if n.contains("aux") { return "slider.horizontal.3" }
            return "dot.radiowaves.left.and.right"
        }
        if n.contains("headphone") || n.contains("headset") || n.contains("arctis") { return "headphones" }
        if n.contains("hdmi") || n.contains("display") || n.contains("nvidia") { return "tv" }
        return "hifispeaker"
    }
}
