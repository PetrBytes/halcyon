import FanControlCore
import SwiftUI

/// Every temperature sensor the Mac reports, grouped by category.
struct SensorsView: View {
    @EnvironmentObject var model: AppModel
    @State private var search = ""

    private var filtered: [Sensor] {
        guard !search.isEmpty else { return model.sensors }
        return model.sensors.filter {
            $0.name.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        List {
            ForEach(SensorGroup.allCases, id: \.self) { group in
                let items = filtered.filter { $0.group == group }
                if !items.isEmpty {
                    Section(group.displayName) {
                        ForEach(items) { s in
                            HStack {
                                Image(systemName: s.isVirtual ? "sum" : group.symbol)
                                    .frame(width: 20).foregroundStyle(.secondary)
                                Text(s.name)
                                Text(s.id).font(.caption.monospaced()).foregroundStyle(.tertiary)
                                if !s.isReliable {
                                    Text("ignored").font(.caption).foregroundStyle(.secondary)
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(.quaternary, in: Capsule())
                                }
                                Spacer()
                                Text(Format.temp(s.celsius)).monospacedDigit()
                                    .foregroundStyle(s.isReliable ? temperatureColor(s.celsius) : .secondary)
                            }
                            .opacity(s.isReliable ? 1 : 0.55)
                            .help(s.isReliable ? "" : "This reading hasn't changed since the app started (or is out of range), so it's probably a fixed value rather than a real temperature. It is not used for the hottest-sensor values or the emergency check.")
                        }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Filter sensors")
        .overlay {
            if model.sensors.isEmpty { Text("Reading sensors…").foregroundStyle(.secondary) }
        }
        .navigationTitle("Sensors")
    }
}
