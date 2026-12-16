import Foundation

/// Human-readable names for SMC temperature keys.
///
/// SMC keys are 4-character codes. Temperature keys start with "T". Apple does
/// not publish what each one means; these names come from community research
/// and are best-effort. Unknown keys still show up, with a generic name.
public enum SensorCatalog {

    /// Exact-match names (mostly Intel Macs, plus common Apple Silicon keys).
    static let known: [String: (String, SensorGroup)] = [
        // Intel CPU
        "TC0P": ("CPU Proximity", .cpu), "TC0D": ("CPU Die", .cpu), "TC0E": ("CPU Die (PECI)", .cpu),
        "TC0F": ("CPU Die (filtered)", .cpu), "TC0H": ("CPU Heatsink", .cpu), "TCXC": ("CPU PECI", .cpu),
        "TCGC": ("CPU Graphics (PECI)", .gpu), "TCSA": ("CPU System Agent", .cpu),
        // Intel GPU
        "TG0P": ("GPU Proximity", .gpu), "TG0D": ("GPU Die", .gpu), "TG0H": ("GPU Heatsink", .gpu),
        "TGDD": ("GPU Die (AMD)", .gpu),
        // Memory
        "TM0P": ("Memory Proximity", .memory), "Tm0P": ("Mainboard Proximity", .other),
        "TM0S": ("Memory Slot 1", .memory),
        // Platform / ambient
        "TA0P": ("Ambient", .ambient), "TA1P": ("Ambient 2", .ambient), "TA0V": ("Ambient Air", .ambient),
        "TaLP": ("Airflow Left", .ambient), "TaRF": ("Airflow Right", .ambient),
        "TW0P": ("Wireless Module", .other), "TPCD": ("Platform Controller Hub Die", .other),
        "TP0P": ("Platform Controller Hub Proximity", .other),
        "Ts0P": ("Palm Rest", .ambient), "Ts1P": ("Palm Rest 2", .ambient),
        "Ts0S": ("Bottom Case", .ambient), "Ts1S": ("Bottom Case 2", .ambient),
        "TL0P": ("Display Proximity", .other),
        // Storage
        "TH0P": ("Drive Proximity", .storage), "TH0a": ("Drive A", .storage), "TH0b": ("Drive B", .storage),
        "TH0x": ("SSD", .storage), "TN0D": ("Northbridge Die", .other),
        // Battery
        "TB0T": ("Battery", .battery), "TB1T": ("Battery 1", .battery), "TB2T": ("Battery 2", .battery),
        "TB3T": ("Battery 3", .battery),
    ]

    /// Name and group for any temperature key.
    public static func describe(key: String) -> (name: String, group: SensorGroup) {
        if let k = known[key] { return k }
        let c = Array(key)
        guard c.count == 4, c[0] == "T" else { return (key, .other) }
        let suffix = String(c[2...3])
        switch c[1] {
        // Apple Silicon: Tp** = performance cores, Te** = efficiency cores, Tg** = GPU.
        case "p": return ("CPU Performance Core \(suffix)", .cpu)
        case "e": return ("CPU Efficiency Core \(suffix)", .cpu)
        case "g": return ("GPU \(suffix)", .gpu)
        case "f": return ("SoC \(suffix)", .cpu)
        case "C": return ("CPU \(String(c[2...3]))", .cpu)
        case "G": return ("GPU \(suffix)", .gpu)
        case "m", "M": return ("Memory \(suffix)", .memory)
        case "H", "N": return ("Storage \(suffix)", .storage)
        case "B": return ("Battery \(suffix)", .battery)
        case "a", "A", "s": return ("Ambient \(suffix)", .ambient)
        default: return ("Sensor \(key)", .other)
        }
    }

    /// The "package" a sensor belongs to, for grouping raw keys into something readable:
    /// e.g. every Tp** key on Apple Silicon is one of the "Performance cores".
    public static func family(key: String) -> String {
        if key.hasPrefix("virtual.") { return "Summary" }
        let c = Array(key)
        guard c.count == 4, c[0] == "T" else { return "Other" }
        switch String(c[0...1]) {
        case "Tp": return "Performance cores"
        case "Te": return "Efficiency cores"
        case "TC": return "CPU die and package"
        case "Tf": return "SoC die"
        case "Tg", "TG": return "Graphics (GPU)"
        case "Tm", "TM": return "Memory"
        case "TH", "TN": return "SSD and storage"
        case "TB": return "Battery"
        case "Ta", "TA": return "Airflow and ambient"
        case "Ts": return "Case surface"
        case "TW": return "Wi-Fi module"
        case "TL": return "Display"
        default: return "Unlabelled (\(String(c[0...1]))…)"
        }
    }

    /// Lowest believable reading for a sensor in this group while the Mac is running.
    /// Chips, memory and storage are never colder than the room; a key that reads 5-10 °C
    /// there is not a live temperature. (On an M2 Pro the Tp** performance-core keys report
    /// placeholder values of 5-8 °C while those cores are idle and real ones under load.)
    public static func minimumPlausible(for group: SensorGroup) -> Double {
        switch group {
        case .cpu, .gpu, .memory, .storage: return 15
        case .battery, .ambient, .other: return 0
        }
    }

    /// Id of the CPU temperature Halcyon shows and its default curve follows.
    public static let cpuSensorID = "virtual.cpu"

    /// How far the CPU temperature leans from the average toward the hottest core, 0...1,
    /// for what the Mac draws: an idle Mac (5 W or less) shows the plain average, and
    /// from 40 W up it shows the hottest core. Without a power reading it sits halfway.
    public static func peakWeight(powerWatts: Double?) -> Double {
        guard let w = powerWatts else { return 0.5 }
        return min(max((w - 5) / 35, 0), 1)
    }

    /// Computed sensors that are handy for fan curves. Ids are stable:
    /// - "virtual.cpu": the CPU temperature. The average of every trusted CPU sensor,
    ///   pulled toward the hottest one as power draw rises (`peakWeight`). One odd key
    ///   or one busy core can't swing it far while the Mac is idle.
    /// - "virtual.cpu.max", "virtual.gpu.max", "virtual.all.max": the hottest of each.
    public static func virtualSensors(from real: [Sensor], powerWatts: Double? = nil) -> [Sensor] {
        func hottest(_ id: String, _ name: String, _ group: SensorGroup, _ list: [Sensor]) -> Sensor? {
            guard let m = list.map(\.celsius).max() else { return nil }
            return Sensor(id: id, name: name, celsius: m, group: group, isVirtual: true)
        }
        let r = real.filter { !$0.isVirtual }
        let cpu = r.filter { $0.group == .cpu }.map(\.celsius)
        var weighted: Sensor?
        if let peak = cpu.max() {
            let average = cpu.reduce(0, +) / Double(cpu.count)
            let celsius = average + (peak - average) * peakWeight(powerWatts: powerWatts)
            weighted = Sensor(id: cpuSensorID, name: "CPU", celsius: celsius, group: .cpu, isVirtual: true)
        }
        return [
            weighted,
            hottest("virtual.cpu.max", "CPU (hottest)", .cpu, r.filter { $0.group == .cpu }),
            hottest("virtual.gpu.max", "GPU (hottest)", .gpu, r.filter { $0.group == .gpu }),
            hottest("virtual.all.max", "Hottest sensor", .other,
                    r.filter { $0.group != .battery && $0.group != .ambient }),
        ].compactMap { $0 }
    }

    /// Virtual sensors first, then by group order, then by name.
    public static func sorted(_ s: [Sensor]) -> [Sensor] {
        let order = Dictionary(uniqueKeysWithValues: SensorGroup.allCases.enumerated().map { ($1, $0) })
        return s.sorted {
            if $0.isVirtual != $1.isVirtual { return $0.isVirtual }
            if $0.group != $1.group { return order[$0.group]! < order[$1.group]! }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
