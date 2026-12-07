import FanControlCore
import FanControlEngine
import SwiftUI

/// The text/icon shown in the macOS menu bar.
struct MenuBarLabel: View {
    @ObservedObject var state: MenuBarState
    @AppStorage(AppPreferences.menuBarShowsRPMKey) private var showRPM = false
    @AppStorage(Format.fahrenheitKey) private var fahrenheit = false

    var body: some View {
        let _ = { Format.fahrenheit = fahrenheit }()
        HStack(spacing: 4) {
            Image(systemName: "fanblades")
            Text(labelText)
        }
    }

    private var labelText: String {
        var parts = [state.temperature.map(Format.degrees) ?? "--"]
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

            BoostButton()

            HStack(spacing: 6) {
                Button("Open Window") {
                    openWindow(id: MainWindow.sceneID)
                    NSApp.activate(ignoringOtherApps: true)
                }
                .buttonStyle(.prominentPremium)
                Button("All Auto") { model.setAllFansAuto() }
                    .help("Give every fan back to macOS in the current profile")
                Spacer()
                Button {
                    AppDelegate.show(.settings)
                } label: { Image(systemName: "gearshape") }
                .buttonStyle(.plainPremium)
                .help("Settings")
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

/// Full-speed boost switch (popover and Fans page). Shows an accent fill while active.
struct BoostButton: View {
    @EnvironmentObject var model: AppModel
    var compact = false

    var body: some View {
        Button { model.toggleBoost() } label: {
            HStack(spacing: 6) {
                Image(systemName: model.boostActive ? "wind.circle.fill" : "wind")
                Text(model.boostActive ? "Stop Boost" : "Boost: Full Speed")
                if !compact { Spacer() }
            }
            .frame(maxWidth: compact ? nil : .infinity)
        }
        .buttonStyle(PremiumButtonStyle(kind: model.boostActive ? .prominent : .standard))
        .disabled(!model.canControlFans && !model.boostActive)
        .help(model.canControlFans
              ? "Run every fan at its maximum speed until you stop it (⇧⌘B). Resets when the app quits."
              : "Install the helper to control the fans.")
    }
}
