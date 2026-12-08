import HalcyonAudio
import HUDKit
import SwiftUI

/// The Mac's own volume mixer: output device, master volume and a row per app.
/// Self-contained, so it can sit in the menu bar panel's Sound tab or in its own window.
/// It only ever touches this Mac's sound; the PC's mixer is `PCMixerView` in the Remote PC window.
struct MixerPanel: View {
    var showsHeader = true
    private var mixer: AudioMixer { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsHeader {
                HStack {
                    Text("This Mac’s Sound").font(.system(size: 15, weight: .semibold, design: .rounded))
                    Spacer()
                    OutputPicker(mixer: mixer)
                }
            }
            MasterRow(mixer: mixer)
            Divider().opacity(0.4)
            AppsSection(mixer: mixer)
        }
        .task { await mixer.demand() }
    }
}

private struct OutputPicker: View {
    let mixer: AudioMixer

    var body: some View {
        Menu {
            ForEach(mixer.outputs) { device in
                Button {
                    mixer.selectOutput(device)
                } label: {
                    if device.id == mixer.defaultOutput {
                        Label(device.name, systemImage: "checkmark")
                    } else {
                        Label(device.name, systemImage: device.symbol)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: mixer.currentOutput?.symbol ?? "speaker.wave.2")
                Text(mixer.currentOutput?.name ?? "Output").lineLimit(1)
            }
            .font(.callout)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Output device")
    }
}

private struct MasterRow: View {
    let mixer: AudioMixer

    var body: some View {
        MixerRow(title: mixer.currentOutput?.name ?? "Output",
                 subtitle: mixer.masterAvailable ? nil : "fixed volume",
                 value: Binding(get: { mixer.masterVolume }, set: { mixer.setMasterVolume($0) }),
                 muted: mixer.masterMuted,
                 onToggleMute: { mixer.toggleMasterMute() }) {
            SymbolTile(symbol: mixer.currentOutput?.symbol ?? "speaker.wave.2")
        }
        .disabled(!mixer.masterAvailable)
    }
}

private struct AppsSection: View {
    let mixer: AudioMixer

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: "Apps")
            if !mixer.perAppSupported {
                Notice(symbol: "info.circle",
                       text: "Per-app volume needs macOS 14.2 or later.")
            } else {
                if mixer.permission == .denied {
                    Notice(symbol: "lock.fill",
                           text: "Halcyon needs System Audio Recording access to change app volumes. It never records or stores audio.",
                           actionTitle: "Open Settings") { mixer.openPermissionSettings() }
                }
                if let error = mixer.lastError {
                    Notice(symbol: "exclamationmark.triangle.fill", text: error)
                }
                if mixer.apps.isEmpty {
                    Text("Apps that play sound show up here.")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 14)
                } else {
                    ForEach(mixer.apps) { app in
                        MixerRow(title: app.name,
                                 value: Binding(get: { app.volume }, set: { mixer.setVolume($0, for: app.id) }),
                                 maxValue: AudioMixer.maxVolume,
                                 muted: app.muted,
                                 isActive: app.isPlaying,
                                 onToggleMute: { mixer.toggleMute(for: app.id) }) {
                            Image(nsImage: AppIcons.icon(for: app.bundleURL))
                                .resizable()
                                .interpolation(.high)
                        }
                        .contextMenu {
                            Button("Reset to 100%") { mixer.reset(app.id) }
                        }
                    }
                }
            }
        }
    }
}

/// An inline hint with an optional action.
struct Notice: View {
    let symbol: String
    let text: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(Palette.warning).padding(.top, 1)
            VStack(alignment: .leading, spacing: 6) {
                Text(text).font(.caption).fixedSize(horizontal: false, vertical: true)
                if let actionTitle, let action {
                    Button(actionTitle, action: action).controlSize(.small).buttonStyle(.premium)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous).fill(Palette.warning.opacity(0.1)))
    }
}

/// The mixer in its own small window (Window › Mac Sound Mixer, ⌥⌘M).
struct MixerWindow: View {
    static let sceneID = "mixer"

    var body: some View {
        ScrollView {
            MixerPanel()
                .padding(18)
        }
        .frame(minWidth: 340, idealWidth: 380, minHeight: 260, idealHeight: 460)
        .buttonStyle(.premium)
        .themed()
    }
}
