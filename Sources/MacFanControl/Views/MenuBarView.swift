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
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Mac Fan Control").font(.headline)
                Spacer()
                if model.isMock {
                    Text("DEMO").font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Capsule().fill(Color.orange.opacity(0.25)))
                }
            }

            if model.emergencyActive {
                Label("Emergency: all fans at full speed", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red).font(.callout)
            }
            if let err = model.lastError {
                Label(err, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    .font(.caption).lineLimit(3)
            }

            // Key temperatures
            let headline = model.sensors.filter(\.isVirtual)
            if !headline.isEmpty {
                VStack(spacing: 4) {
                    ForEach(headline) { s in
                        HStack {
                            Text(s.name)
                            Spacer()
                            Text(Format.temp(s.celsius)).monospacedDigit()
                                .foregroundStyle(temperatureColor(s.celsius))
                        }
                    }
                }
                Divider()
            }

            // Fans
            if model.fans.isEmpty {
                Text("No fans found on this Mac.").foregroundStyle(.secondary)
            }
            ForEach(model.fans) { fan in
                let setting = model.activeProfile.setting(for: String(fan.id))
                HStack {
                    Image(systemName: "fanblades")
                    VStack(alignment: .leading) {
                        Text(fan.name)
                        Text(modeDescription(setting)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(Format.rpm(fan.currentRPM)).monospacedDigit()
                }
            }
            Divider()

            // Profile switcher
            Picker("Profile", selection: Binding(
                get: { model.activeProfile.id },
                set: { model.selectProfile($0) })) {
                ForEach(model.library.profiles) { p in Text(p.name).tag(p.id) }
            }

            HStack {
                Button("Open Window") {
                    openWindow(id: MainWindow.sceneID)
                    NSApp.activate(ignoringOtherApps: true)
                }
                Button("All Auto") { model.setAllFansAuto() }
                    .help("Give every fan back to macOS in the current profile")
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear { model.popoverVisible = true }
        .onDisappear { model.popoverVisible = false }
    }

    private func modeDescription(_ s: FanSetting) -> String {
        switch s.mode {
        case .auto: return "Auto (macOS)"
        case .fixed: return "Fixed \(Format.percent(s.fixedPercent))"
        case .curve: return "Curve: " + (model.activeProfile.curve(id: s.curveID)?.name ?? "none")
        }
    }
}
