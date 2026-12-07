import FanControlCore
import FanControlEngine
import SwiftUI

/// One card per fan: live speed plus the mode picker (Auto / Fixed / Curve).
struct FansView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if model.fans.isEmpty {
                    Text("No fans found on this Mac.").foregroundStyle(.secondary).padding(.top, 40)
                }
                ForEach(model.fans) { fan in
                    FanCard(fan: fan, setting: model.fanSettingBinding(fan.id))
                }
            }
            .padding(18)
        }
        .navigationTitle("Fans")
    }
}

struct FanCard: View {
    @EnvironmentObject var model: AppModel
    let fan: Fan
    @Binding var setting: FanSetting

    private var input: FanInput { FanInput(key: String(fan.id), minRPM: fan.minRPM, maxRPM: fan.maxRPM) }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: "fanblades.fill").font(.title2)
                    Text(fan.name).font(.title3.bold())
                    Spacer()
                    Text(Format.rpm(fan.currentRPM)).font(.title2.monospacedDigit())
                }
                ProgressView(value: (fan.currentRPM - fan.minRPM).clampedTo(0...max(1, fan.maxRPM - fan.minRPM)),
                             total: max(1, fan.maxRPM - fan.minRPM))
                HStack {
                    Text("Range \(Int(fan.minRPM))–\(Int(fan.maxRPM)) rpm")
                    Spacer()
                    if let t = fan.targetRPM { Text("Target \(Format.rpm(t))") }
                    Text(fan.isManual ? "Manual" : "System").padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill((fan.isManual ? Color.accentColor : Color.gray).opacity(0.2)))
                }
                .font(.caption).foregroundStyle(.secondary)

                Picker("Mode", selection: $setting.mode) {
                    ForEach(FanMode.allCases) { m in Text(m.displayName).tag(m) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                switch setting.mode {
                case .auto:
                    Text("macOS controls this fan.").foregroundStyle(.secondary)
                case .fixed:
                    HStack {
                        Slider(value: $setting.fixedPercent, in: 0...100, step: 1)
                        Text("\(Format.percent(setting.fixedPercent)) · \(Format.rpm(input.rpm(forPercent: setting.fixedPercent)))")
                            .monospacedDigit().frame(width: 140, alignment: .trailing)
                    }
                case .curve:
                    curveControls
                }
            }
            .padding(6)
        }
    }

    @ViewBuilder private var curveControls: some View {
        let curves = model.activeProfile.curves
        if curves.isEmpty {
            HStack {
                Text("No curves yet.").foregroundStyle(.secondary)
                Button("Create Curve") { setting.curveID = model.addCurve() }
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
                    Text("Curve has no readable sensor, fan left on Auto").foregroundStyle(.orange)
                }
            }
            .onAppear { if setting.curveID == nil { setting.curveID = curves[0].id } }
        }
    }
}

extension Double {
    func clampedTo(_ r: ClosedRange<Double>) -> Double { Swift.min(Swift.max(self, r.lowerBound), r.upperBound) }
}
