import FanControlCore
import FanControlEngine
import HUDKit
import SwiftUI

/// List of curves on the left, the selected curve's editor on the right.
struct CurvesView: View {
    @EnvironmentObject var model: AppModel
    @State private var selected: UUID?

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(model.activeProfile.curves, selection: $selected) { c in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.name).font(.body.weight(.medium))
                        if let out = model.curveOutputs[c.id] {
                            Text("\(Format.temp(model.curveTemperatures[c.id])) → \(Format.percent(out))")
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    .padding(.vertical, 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoverHighlight(inset: -4)
                    .tag(c.id)
                }
                .seeThroughUnderTheme()
                Divider()
                HStack {
                    Button { selected = model.addCurve() } label: { Image(systemName: "plus") }
                        .help("Add curve")
                    Button {
                        if let id = selected { model.deleteCurve(id); selected = model.activeProfile.curves.first?.id }
                    } label: { Image(systemName: "minus") }
                        .disabled(selected == nil)
                        .help("Delete curve (fans using it go back to Auto)")
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(8)
            }
            .frame(width: 210)

            Divider()

            if let id = selected, model.activeProfile.curves.contains(where: { $0.id == id }) {
                CurveDetailView(curveID: id).id(id)
            } else if model.activeProfile.curves.isEmpty {
                ScrollView {
                    HeroState(art: .symbol("chart.xyaxis.line"), title: "Shape your own fan curve",
                              message: "Tell each fan how fast to spin at each temperature: quiet when the Mac is cool, full speed only when it needs it.") {
                        Button("Create a Curve") { selected = model.addCurve() }
                            .buttonStyle(.prominentPremium)
                    }
                    .padding(Theme.pagePadding)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "chart.xyaxis.line").font(.largeTitle).foregroundStyle(.secondary)
                    Text("Select a curve").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Curves")
        .onAppear { if selected == nil { selected = model.activeProfile.curves.first?.id } }
        .onChange(of: model.activeProfile.id) { _, _ in selected = model.activeProfile.curves.first?.id }
    }
}

/// Everything about one curve: graph, sensors, mixing, hysteresis and smoothing.
struct CurveDetailView: View {
    @EnvironmentObject var model: AppModel
    let curveID: UUID
    @State private var selectedPoint: Int?

    var body: some View {
        let curve = model.curveBinding(curveID)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    TextField("Name", text: curve.name).textFieldStyle(.roundedBorder).font(.title3)
                        .frame(maxWidth: 320)
                    Spacer()
                    Menu("Presets") {
                        ForEach(CurvePreset.allCases) { preset in
                            Button(preset.rawValue) {
                                curve.wrappedValue.setPoints(preset.points)
                                selectedPoint = nil
                            }
                        }
                    }
                    .frame(width: 110)
                }

                CurveEditorView(points: curve.points, selection: $selectedPoint,
                                liveTemperature: model.curveTemperatures[curveID],
                                liveOutput: model.curveOutputs[curveID])
                    .frame(height: 300)
                    .card(padding: 10)

                pointEditor(curve)

                Text("Click the graph to add a point, drag points to move them, right-click a point (or select it and press Delete) to remove it. Select a point to type its exact temperature and speed. At 0% the fan is off (macOS may stop it); use 1% to keep it at its minimum speed.")
                    .font(.caption).foregroundStyle(.secondary)

                usedBy

                VStack(alignment: .leading, spacing: 10) {
                    Text("Response").font(.headline)
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("Combine sensors", selection: curve.mix) {
                            ForEach(MixFunction.allCases) { m in Text(m.displayName).tag(m) }
                        }
                        .frame(maxWidth: 320)
                        LabeledSlider(title: "Hysteresis", value: curve.hysteresis, range: 0...10, step: 0.5,
                                      format: { Format.tempDelta($0) },
                                      help: "Fans speed up right away, but only slow down after the temperature has dropped this much. Stops fans revving up and down.")
                        LabeledSlider(title: "Response time", value: curve.responseTime, range: 0...20, step: 0.5,
                                      format: { $0 == 0 ? "Instant" : String(format: "%.1f s", $0) },
                                      help: "How gradually the fan moves to a new speed. Higher is smoother and quieter.")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()

                VStack(alignment: .leading, spacing: 10) {
                    Text("Sensors").font(.headline)
                    SensorPicker(selection: curve.sensorIDs)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
            }
            .padding(Theme.pagePadding)
            .buttonStyle(.premium)
        }
    }

    @ViewBuilder private func pointEditor(_ curve: Binding<FanCurve>) -> some View {
        if let i = selectedPoint, curve.wrappedValue.points.indices.contains(i) {
            let pts = curve.wrappedValue.points
            let lower = i > 0 ? pts[i - 1].temperature + 1 : FanCurve.temperatureRange.lowerBound
            let upper = i < pts.count - 1 ? pts[i + 1].temperature - 1 : FanCurve.temperatureRange.upperBound
            HStack(spacing: 16) {
                Text("Point \(i + 1)").bold()
                let temp = Binding(get: { pts[i].temperature },
                                   set: { curve.wrappedValue.points[i].temperature = $0.rounded().clampedTo(lower...max(lower, upper)) })
                let speed = Binding(get: { pts[i].percent },
                                    set: { curve.wrappedValue.points[i].percent = $0.rounded().clampedTo(0...100) })
                NumberField(title: "Temperature", unit: "°C", value: temp, range: lower...max(lower, upper))
                NumberField(title: "Speed", unit: "%", value: speed, range: 0...100)
                Spacer()
                Button("Delete Point") {
                    curve.wrappedValue.points.remove(at: i)
                    selectedPoint = nil
                }
                .disabled(pts.count <= 2)
            }
        }
    }

    @ViewBuilder private var usedBy: some View {
        let users = model.fans.filter {
            let s = model.activeProfile.setting(for: String($0.id))
            return s.mode == .curve && s.curveID == curveID
        }
        Text(users.isEmpty ? "Not used by any fan yet. Pick it on the Fans page."
                           : "Used by: " + users.map(\.name).joined(separator: ", "))
            .font(.callout).foregroundStyle(.secondary)
    }
}

struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String
    let help: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).frame(width: 110, alignment: .leading)
                Slider(value: $value, in: range, step: step)
                Text(format(value)).monospacedDigit().frame(width: 70, alignment: .trailing)
            }
            Text(help).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Checkbox list of every sensor, grouped. Ticked sensors feed the curve.
struct SensorPicker: View {
    @EnvironmentObject var model: AppModel
    @Binding var selection: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if selection.isEmpty {
                Text("Pick at least one sensor, otherwise fans on this curve stay on Auto.")
                    .foregroundStyle(Palette.warning).font(.callout)
            }
            // Selected sensors that this Mac doesn't report (e.g. profile from another Mac).
            let missing = selection.filter { id in !model.sensors.contains { $0.id == id } }
            ForEach(missing, id: \.self) { id in
                Toggle(isOn: binding(for: id)) {
                    Text("\(id) (not found on this Mac)").foregroundStyle(.secondary)
                }
            }
            ForEach(SensorGroup.allCases, id: \.self) { group in
                // Junk keys are left out unless a curve already uses them.
                let items = model.sensors.filter { $0.group == group && ($0.isReliable || selection.contains($0.id)) }
                if !items.isEmpty {
                    Text(group.displayName).font(.caption.bold()).foregroundStyle(.secondary).padding(.top, 4)
                    ForEach(items) { s in
                        Toggle(isOn: binding(for: s.id)) {
                            HStack {
                                Text(s.name)
                                Spacer()
                                Text(Format.temp(s.celsius)).monospacedDigit()
                                    .foregroundStyle(temperatureColor(s.celsius))
                            }
                        }
                        .padding(.vertical, 1)
                        .hoverHighlight(inset: -3)
                    }
                }
            }
        }
        .toggleStyle(.checkbox)
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(
            get: { selection.contains(id) },
            set: { on in
                if on { if !selection.contains(id) { selection.append(id) } } else { selection.removeAll { $0 == id } }
            })
    }
}

/// Ready-made shapes to start from.
enum CurvePreset: String, CaseIterable, Identifiable {
    case silent = "Silent"
    case balanced = "Balanced"
    case performance = "Performance"
    case flat50 = "Flat 50%"

    var id: String { rawValue }

    var points: [CurvePoint] {
        switch self {
        case .silent:
            return [.init(temperature: 50, percent: 0), .init(temperature: 70, percent: 20),
                    .init(temperature: 85, percent: 60), .init(temperature: 95, percent: 100)]
        case .balanced:
            return FanCurve.defaultCurve().points
        case .performance:
            return [.init(temperature: 35, percent: 20), .init(temperature: 55, percent: 50),
                    .init(temperature: 70, percent: 80), .init(temperature: 80, percent: 100)]
        case .flat50:
            return [.init(temperature: 30, percent: 50), .init(temperature: 100, percent: 50)]
        }
    }
}

/// A label, a number you can type into (Return or clicking away applies it) and a stepper.
struct NumberField: View {
    let title: String
    let unit: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
            TextField(title, value: $value, format: .number.precision(.fractionLength(0)))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 52)
                .monospacedDigit()
            Text(unit).foregroundStyle(.secondary)
            Stepper(title, value: $value, in: range, step: 1).labelsHidden()
        }
    }
}
