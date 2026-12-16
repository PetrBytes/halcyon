import FanControlCore
import FanControlEngine
import HUDKit
import SwiftUI

/// One card per fan: live speed plus the mode picker (Auto / Fixed / Curve).
struct FansView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.spacing) {
                HStack(alignment: .center) {
                    PageHeader(title: "Fans", subtitle: subtitle)
                    BoostButton(compact: true)
                }
                FansTemperatureStrip()
                if model.fans.isEmpty {
                    Text("No fans found on this Mac.").foregroundStyle(.secondary).padding(.top, 40)
                }
                ForEach(model.fans) { fan in
                    FanCard(fan: fan, setting: model.fanSettingBinding(fan.id))
                }
            }
            .padding(Theme.pagePadding)
        }
        .navigationTitle("Fans")
    }

    private var subtitle: String {
        let manual = model.fans.filter(\.isManual).count
        if model.fans.isEmpty { return "" }
        return manual == 0 ? "macOS is controlling every fan" : "\(manual) of \(model.fans.count) fans under your control"
    }
}

/// The top of the Fans page: the temperatures the fans answer to, big enough to read from
/// across the room.
private struct FansTemperatureStrip: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 12) {
            tile("CPU", symbol: "cpu", celsius: model.sensor(id: SensorCatalog.cpuSensorID)?.celsius)
            tile("GPU", symbol: "rectangle.3.group", celsius: model.sensor(id: "virtual.gpu.max")?.celsius)
            tile("Hottest", symbol: "flame", celsius: model.sensor(id: "virtual.all.max")?.celsius)
        }
    }

    private func tile(_ title: String, symbol: String, celsius: Double?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(Format.temp(celsius))
                .font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(celsius.map(temperatureColor) ?? Color.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(CardSurface())
        .accessibilityElement(children: .combine)
    }
}

struct FanCard: View {
    @EnvironmentObject var model: AppModel
    let fan: Fan
    @Binding var setting: FanSetting

    private var input: FanInput { FanInput(key: String(fan.id), minRPM: fan.minRPM, maxRPM: fan.maxRPM) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 40, height: 40)
                    Image(systemName: "fanblades.fill").font(.system(size: 19, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(fan.name).font(.headline)
                    Text("Range \(Int(fan.minRPM))–\(Int(fan.maxRPM)) rpm").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(fan.currentRPM < 1 ? "Stopped" : Format.rpm(fan.currentRPM))
                        .font(.system(size: 24, weight: .semibold, design: .rounded).monospacedDigit())
                    HStack(spacing: 6) {
                        if let t = fan.targetRPM, fan.isManual { Text("target \(Format.rpm(t))").font(.caption).foregroundStyle(.secondary) }
                        Tag(text: fan.isManual ? "Manual" : "System", tint: fan.isManual ? .accentColor : .secondary)
                    }
                }
            }

            MeterBar(fraction: fan.maxRPM > 0 ? fan.currentRPM / fan.maxRPM : 0)

            PillPicker(options: [(FanMode.auto, "Auto", "sparkles"),
                                 (FanMode.fixed, "Fixed", "slider.horizontal.3"),
                                 (FanMode.curve, "Curve", "chart.xyaxis.line")],
                       selection: $setting.mode)

            Group {
                switch setting.mode {
                case .auto:
                    Label("macOS controls this fan and stops it when the Mac is cool.", systemImage: "applelogo")
                        .font(.callout).foregroundStyle(.secondary)
                case .fixed:
                    HStack(spacing: 12) {
                        Slider(value: $setting.fixedPercent, in: 0...100, step: 1)
                        Text("\(Format.percent(setting.fixedPercent)) · \(Format.rpm(input.rpm(forPercent: setting.fixedPercent)))")
                            .monospacedDigit().foregroundStyle(.secondary).frame(width: 130, alignment: .trailing)
                    }
                case .curve:
                    curveControls
                }
            }
            .transition(.opacity)
            .animation(.easeOut(duration: 0.15), value: setting.mode)
        }
        .card(padding: 18)
    }

    @ViewBuilder private var curveControls: some View {
        let curves = model.activeProfile.curves
        if curves.isEmpty {
            HStack {
                Text("No curves yet.").foregroundStyle(.secondary)
                Button("Create Curve") { setting.curveID = model.addCurve() }.buttonStyle(.prominentPremium)
            }
        } else {
            HStack {
                Picker("Curve", selection: Binding(
                    get: { setting.curveID ?? curves[0].id },
                    set: { setting.curveID = $0 })) {
                    ForEach(curves) { c in Text(c.name).tag(c.id) }
                }
                .frame(maxWidth: 260)
                Spacer()
                if let id = setting.curveID, let out = model.curveOutputs[id] {
                    Text(out < CurveController.fanOffBelowPercent
                         ? "\(Format.temp(model.curveTemperatures[id])) → 0% · off (macOS may stop the fan)"
                         : "\(Format.temp(model.curveTemperatures[id])) → \(Format.percent(out)) · \(Format.rpm(input.rpm(forPercent: out)))")
                        .monospacedDigit().foregroundStyle(.secondary)
                } else if setting.curveID != nil {
                    Text("Curve has no readable sensor, fan left on Auto").foregroundStyle(Palette.warning)
                }
            }
            .onAppear { if setting.curveID == nil { setting.curveID = curves[0].id } }
        }
    }
}

extension Double {
    func clampedTo(_ r: ClosedRange<Double>) -> Double { Swift.min(Swift.max(self, r.lowerBound), r.upperBound) }
}
