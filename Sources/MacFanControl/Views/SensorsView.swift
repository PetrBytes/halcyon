import FanControlCore
import SwiftUI

/// Temperatures grouped the way people think about a Mac: CPU, GPU, memory, storage...
///
/// Each group is made of "packages" (e.g. the CPU's performance cores), each showing an
/// average and the hottest reading. Expand a package to see the raw SMC keys behind it.
/// Keys that aren't real temperatures are hidden unless "Show ignored sensors" is on.
struct SensorsView: View {
    @EnvironmentObject var model: AppModel
    @State private var search = ""
    @State private var showIgnored = false
    @State private var expanded: Set<String> = []

    /// One package: all sensors of a family within a group.
    struct Package: Identifiable {
        let id: String
        let name: String
        let sensors: [Sensor]
        var average: Double? { sensors.isEmpty ? nil : sensors.map(\.celsius).reduce(0, +) / Double(sensors.count) }
        var hottest: Double? { sensors.map(\.celsius).max() }
    }

    private var visible: [Sensor] {
        model.sensors.filter { s in
            !s.isVirtual && (showIgnored || s.isReliable)
                && (search.isEmpty || s.name.localizedCaseInsensitiveContains(search)
                    || s.id.localizedCaseInsensitiveContains(search)
                    || SensorCatalog.family(key: s.id).localizedCaseInsensitiveContains(search))
        }
    }

    private func packages(in group: SensorGroup, from sensors: [Sensor]) -> [Package] {
        let inGroup = sensors.filter { $0.group == group }
        let byFamily = Dictionary(grouping: inGroup) { SensorCatalog.family(key: $0.id) }
        return byFamily.map { Package(id: "\(group.rawValue).\($0.key)", name: $0.key,
                                      sensors: $0.value.sorted { $0.id < $1.id }) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        let sensors = visible
        let ignoredCount = model.sensors.filter { !$0.isVirtual && !$0.isReliable }.count
        List {
            Section("Summary") {
                ForEach(model.sensors.filter(\.isVirtual)) { s in
                    HStack {
                        Image(systemName: "sum").frame(width: 20).foregroundStyle(.secondary)
                        Text(s.name)
                        Spacer()
                        Text(Format.temp(s.celsius)).monospacedDigit().foregroundStyle(temperatureColor(s.celsius))
                    }
                }
            }
            ForEach(SensorGroup.allCases, id: \.self) { group in
                let pkgs = packages(in: group, from: sensors)
                if !pkgs.isEmpty {
                    Section(group.displayName) {
                        ForEach(pkgs) { pkg in packageRow(pkg, group: group) }
                    }
                }
            }
            Section {
                Toggle("Show ignored sensors (\(ignoredCount))", isOn: $showIgnored)
                Text("Ignored sensors are SMC keys that never change (fixed limits, not temperatures) or that read colder than a running chip can be. Idle performance cores on Apple Silicon report placeholder values around 5-8 °C and come back as soon as they're busy. Ignored readings are never used for the \"hottest\" values or the emergency check.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .searchable(text: $search, prompt: "Filter sensors")
        .overlay {
            if model.sensors.isEmpty { Text("Reading sensors…").foregroundStyle(.secondary) }
        }
        .navigationTitle("Sensors")
    }

    private func packageRow(_ pkg: Package, group: SensorGroup) -> some View {
        DisclosureGroup(isExpanded: Binding(
            get: { expanded.contains(pkg.id) || !search.isEmpty },
            set: { if $0 { expanded.insert(pkg.id) } else { expanded.remove(pkg.id) } })) {
            ForEach(pkg.sensors) { s in sensorRow(s) }
        } label: {
            HStack {
                Image(systemName: group.symbol).frame(width: 20).foregroundStyle(.secondary)
                Text(pkg.name)
                Text("\(pkg.sensors.count) sensor\(pkg.sensors.count == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.tertiary)
                Spacer()
                if pkg.sensors.count > 1, let avg = pkg.average {
                    Text("avg \(Format.temp(avg))").font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
                if let hot = pkg.hottest {
                    Text(Format.temp(hot)).monospacedDigit().foregroundStyle(temperatureColor(hot))
                        .frame(minWidth: 44, alignment: .trailing)
                        .help("Hottest sensor in this package")
                }
            }
        }
    }

    private func sensorRow(_ s: Sensor) -> some View {
        HStack {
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
    }
}
