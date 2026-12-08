import AppKit
import FanControlCore
import FanControlEngine
import HUDKit
import SwiftUI

/// Fans tab: temperatures, every fan with its speed and mode, and the profile / boost controls.
struct FansTab: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(PanelKeys.fansTemperatures) private var showTemperatures = true

    var body: some View {
        VStack(spacing: 8) {
            if model.emergencyActive {
                PanelNotice(text: "Emergency: every controlled fan is at full speed.",
                            symbol: "exclamationmark.triangle.fill", tint: Palette.critical)
            }
            if let error = model.lastError {
                PanelNotice(text: error, symbol: "exclamationmark.circle", tint: Palette.warning)
            }
            if showTemperatures {
                PanelModule("Temperatures", symbol: "thermometer.medium") { TemperatureTiles(includeHottest: true) }
            }
            PanelModule("Fans", symbol: "fanblades") {
                if model.fans.isEmpty {
                    Text("No fans found on this Mac.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(model.fans) { fan in
                    PanelFanRow(fan: fan)
                    if fan.id != model.fans.last?.id { Divider().opacity(0.5) }
                }
            } accessory: {
                if model.isMock { Tag(text: "DEMO", tint: Palette.warning) }
            }
            PanelModule("Control", symbol: "slider.horizontal.3") {
                HStack {
                    Text("Profile").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Picker("Profile", selection: Binding(get: { model.activeProfile.id },
                                                         set: { model.selectProfile($0) })) {
                        ForEach(model.library.profiles) { p in Text(p.name).tag(p.id) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
                HStack(spacing: 6) {
                    BoostButton()
                    Button("All Auto") { model.setAllFansAuto() }
                        .help("Give every fan back to macOS in the current profile")
                }
                .controlSize(.small)
                if !model.canControlFans && !model.isMock && model.installHelper != nil {
                    HStack(spacing: 8) {
                        Image(systemName: "lock").foregroundStyle(Palette.warning)
                        Text("Install the helper to change fan speeds.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(model.helperBusy ? "Installing…" : "Install…") { model.runHelperInstall() }
                            .buttonStyle(.prominentPremium)
                            .controlSize(.small)
                            .disabled(model.helperBusy)
                    }
                }
            }
        }
    }
}

/// CPU / GPU (and optionally the hottest sensor) as big tiles.
struct TemperatureTiles: View {
    @EnvironmentObject var model: AppModel
    var includeHottest = false

    var body: some View {
        HStack(spacing: 8) {
            tile("cpu", "CPU", model.sensor(id: "virtual.cpu.max")?.celsius)
            tile("rectangle.3.group", "GPU", model.sensor(id: "virtual.gpu.max")?.celsius)
            if includeHottest {
                tile("flame", "Hottest", model.sensor(id: "virtual.all.max")?.celsius)
            }
        }
    }

    private func tile(_ symbol: String, _ caption: String, _ celsius: Double?) -> some View {
        StatTile(symbol: symbol, caption: caption, value: Format.temp(celsius), tint: celsius.map(heatTint) ?? .secondary)
    }

    /// Plain text while normal, warm colours only when it matters.
    private func heatTint(_ c: Double) -> Color { c >= 90 ? Palette.critical : c >= 75 ? Palette.warning : .primary }
}

/// One fan: name, speed, a speed bar and a menu to change its mode right here.
struct PanelFanRow: View {
    @EnvironmentObject var model: AppModel
    let fan: Fan

    var body: some View {
        let setting = model.activeProfile.setting(for: String(fan.id))
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "fanblades.fill")
                    .foregroundStyle(fan.isManual ? Color.accentColor : Color.secondary)
                    .frame(width: 16)
                Text(fan.name).font(.callout.weight(.medium))
                Spacer()
                Text(fan.currentRPM < 1 ? "Stopped" : Format.rpm(fan.currentRPM))
                    .font(.callout.weight(.semibold).monospacedDigit())
            }
            MeterBar(fraction: fan.maxRPM > 0 ? fan.currentRPM / fan.maxRPM : 0)
            Menu {
                Button("Auto (macOS)") { update { $0.mode = .auto } }
                Menu("Fixed speed") {
                    ForEach([0, 25, 40, 50, 60, 75, 100], id: \.self) { percent in
                        Button("\(percent)%") {
                            update { $0.mode = .fixed; $0.fixedPercent = Double(percent) }
                        }
                    }
                }
                let curves = model.activeProfile.curves
                if !curves.isEmpty {
                    Menu("Curve") {
                        ForEach(curves) { curve in
                            Button(curve.name) { update { $0.mode = .curve; $0.curveID = curve.id } }
                        }
                    }
                }
                Divider()
                Button("Edit Curves…") { AppDelegate.show(.curves) }
            } label: {
                Text(modeDescription(setting)).font(.caption)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Change how this fan is controlled")
        }
        .padding(.vertical, 2)
    }

    private func update(_ change: (inout FanSetting) -> Void) {
        var s = model.activeProfile.setting(for: String(fan.id))
        change(&s)
        model.activeProfile.updateSetting(s)
    }

    private func modeDescription(_ s: FanSetting) -> String {
        switch s.mode {
        case .auto: return "Auto (macOS)"
        case .fixed: return "Fixed \(Format.percent(s.fixedPercent))"
        case .curve: return "Curve: " + (model.activeProfile.curve(id: s.curveID)?.name ?? "none")
        }
    }
}

/// Full-speed boost switch (panel and Fans page). Shows an accent fill while active.
struct BoostButton: View {
    @EnvironmentObject var model: AppModel
    var compact = false

    var body: some View {
        Button { model.toggleBoost() } label: {
            HStack(spacing: 6) {
                Image(systemName: model.boostActive ? "wind.circle.fill" : "wind")
                Text(model.boostActive ? "Stop Boost" : "Boost: Full Speed")
                if !compact { Spacer(minLength: 0) }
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

/// A one-line warning or error inside the panel.
struct PanelNotice: View {
    let text: String
    let symbol: String
    let tint: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).font(.caption).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.opacity(0.12)))
    }
}
