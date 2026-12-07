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
                                Spacer()
                                Text(Format.temp(s.celsius)).monospacedDigit()
                                    .foregroundStyle(temperatureColor(s.celsius))
                            }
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
