import FanControlCore
import FanControlEngine
import SwiftUI

/// The text/icon shown in the macOS menu bar.
struct MenuBarLabel: View {
    @ObservedObject var state: MenuBarState
    @AppStorage(AppPreferences.menuBarShowsRPMKey) private var showRPM = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "fanblades")
            Text(labelText)
        }
    }

    private var labelText: String {
        var parts = [state.temperature.map { "\($0)°C" } ?? "--"]
        if showRPM, let rpm = state.rpm { parts.append("\(rpm)") }
        return parts.joined(separator: " ")
    }
}

/// The popover that opens when you click the menu bar item.
struct MenuBarView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "fanblades.fill").foregroundStyle(Color.accentColor)
                Text("Mac Fan Control").font(.headline)
                Spacer()
                if model.isMock { Tag(text: "DEMO", tint: .orange) }
            }

            if model.emergencyActive {
                Label("Emergency: all fans at full speed", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red).font(.callout)
            }
            if let err = model.lastError {
                Label(err, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    .font(.caption).lineLimit(3)
            }

            // Key temperatures as three compact tiles
            let headline = model.sensors.filter(\.isVirtual)
            if !headline.isEmpty {
                HStack(spacing: 8) {
                    ForEach(headline) { s in
                        VStack(spacing: 2) {
                            Text(Format.temp(s.celsius))
                                .font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(temperatureColor(s.celsius))
                            Text(shortName(s)).font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous).fill(Theme.hoverFill))
                    }
                }
            }

            // Fans
            VStack(spacing: 4) {
                if model.fans.isEmpty {
                    Text("No fans found on this Mac.").foregroundStyle(.secondary)
                }
                ForEach(model.fans) { fan in
                    let setting = model.activeProfile.setting(for: String(fan.id))
                    HStack(spacing: 10) {
                        Image(systemName: "fanblades").foregroundStyle(.secondary).frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(fan.name)
                            Text(modeDescription(setting)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(fan.currentRPM < 1 ? "Stopped" : Format.rpm(fan.currentRPM))
                            .monospacedDigit()
                    }
                    .padding(.vertical, 4)
                    .hoverHighlight(inset: -4)
                }
            }

            Divider().opacity(0.5)

            Picker("Profile", selection: Binding(
                get: { model.activeProfile.id },
                set: { model.selectProfile($0) })) {
                ForEach(model.library.profiles) { p in Text(p.name).tag(p.id) }
            }

            HStack(spacing: 6) {
                Button("Open Window") {
                    openWindow(id: MainWindow.sceneID)
                    NSApp.activate(ignoringOtherApps: true)
                }
                .buttonStyle(.prominentPremium)
                Button("All Auto") { model.setAllFansAuto() }
                    .help("Give every fan back to macOS in the current profile")
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.plainPremium)
            }
            .buttonStyle(.premium)
            .controlSize(.small)
        }
        .padding(16)
        .frame(width: 320)
        .onAppear { model.popoverVisible = true }
        .onDisappear { model.popoverVisible = false }
    }

    private func shortName(_ s: Sensor) -> String {
        switch s.id {
        case "virtual.cpu.max": return "CPU"
        case "virtual.gpu.max": return "GPU"
        case "virtual.all.max": return "Hottest"
        default: return s.name
        }
    }

    private func modeDescription(_ s: FanSetting) -> String {
        switch s.mode {
        case .auto: return "Auto (macOS)"
        case .fixed: return "Fixed \(Format.percent(s.fixedPercent))"
        case .curve: return "Curve: " + (model.activeProfile.curve(id: s.curveID)?.name ?? "none")
        }
    }
}
