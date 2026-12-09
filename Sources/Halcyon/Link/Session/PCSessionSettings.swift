import Foundation
import Observation
import SwiftUI

/// What the PC session shows and how it looks. Everything the person can customise lives
/// here, saved as one JSON value in UserDefaults (`pcSession.settings`).
struct PCSessionSettings: Codable, Equatable {
    enum TileKind: String, Codable, CaseIterable, Identifiable {
        case cpu, gpu, power, memory, network, disks, temps, cores, processes, game, claude, system, battery, clock
        var id: String { rawValue }

        var title: String {
            switch self {
            case .cpu: return "CPU"
            case .gpu: return "GPU"
            case .power: return "Power draw"
            case .memory: return "Memory"
            case .network: return "Network"
            case .disks: return "Disks"
            case .temps: return "Temperatures and fans"
            case .cores: return "Cores"
            case .processes: return "Processes"
            case .game: return "Game"
            case .claude: return "Claude usage"
            case .system: return "This PC"
            case .battery: return "Battery"
            case .clock: return "Clock"
            }
        }

        var symbol: String {
            switch self {
            case .cpu: return "cpu"
            case .gpu: return "rectangle.3.group"
            case .power: return "bolt.fill"
            case .memory: return "memorychip"
            case .network: return "network"
            case .disks: return "internaldrive"
            case .temps: return "thermometer.medium"
            case .cores: return "square.grid.3x3"
            case .processes: return "list.bullet"
            case .game: return "gamecontroller.fill"
            case .claude: return "sparkle"
            case .system: return "pc"
            case .battery: return "battery.75percent"
            case .clock: return "clock"
            }
        }
    }

    enum TileSize: String, Codable, CaseIterable, Identifiable {
        case small, wide, tall, large
        var id: String { rawValue }
        var title: String {
            switch self {
            case .small: return "Small"
            case .wide: return "Wide"
            case .tall: return "Tall"
            case .large: return "Large"
            }
        }
        /// Columns and rows it takes.
        var span: (Int, Int) {
            switch self {
            case .small: return (1, 1)
            case .wide: return (2, 1)
            case .tall: return (1, 2)
            case .large: return (2, 2)
            }
        }
    }

    struct Tile: Codable, Equatable, Identifiable {
        var kind: TileKind
        var size: TileSize
        var visible: Bool
        var id: TileKind { kind }

        init(kind: TileKind, size: TileSize, visible: Bool) {
            self.kind = kind
            self.size = size
            self.visible = visible
        }
    }

    /// A saved tile whose kind this version doesn't have (the old mixer) is dropped, not fatal.
    private struct LossyTile: Decodable {
        let tile: Tile?
        init(from decoder: Decoder) throws {
            tile = try? Tile(from: decoder)
        }
    }

    enum Backdrop: String, Codable, CaseIterable, Identifiable {
        case sky, gradient, black
        var id: String { rawValue }
        var title: String {
            switch self {
            case .sky: return "Night sky"
            case .gradient: return "Gradient"
            case .black: return "Black"
            }
        }
    }

    enum Density: String, Codable, CaseIterable, Identifiable {
        case comfortable, compact
        var id: String { rawValue }
        var title: String { self == .comfortable ? "Roomy" : "Compact" }
    }

    var tiles: [Tile] = Self.defaultTiles
    var palette: String = SessionPalette.kingfisher.id
    var backdrop: Backdrop = .sky
    var density: Density = .comfortable
    /// Seconds between updates from the PC: 1 (live), 2 or 5 (light on the network).
    var every: Int = 1
    /// How much history the graphs show, in seconds.
    var graphSeconds: Int = 120
    /// Opens in full screen (otherwise in a window).
    var fullScreen = true
    /// The list of devices down the left side.
    var sidebar = true
    /// The frame rate of the game in front (the PC listens for frames only while this is on).
    var gameStats = true
    /// The lines the power graphs draw (PowerSeries ids): the total and any of the parts.
    var powerSeries: [String] = ["total", "cpu", "gpu"]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = PCSessionSettings()
        tiles = (try? c.decode([LossyTile].self, forKey: .tiles))?.compactMap(\.tile) ?? defaults.tiles
        palette = (try? c.decode(String.self, forKey: .palette)) ?? defaults.palette
        backdrop = (try? c.decode(Backdrop.self, forKey: .backdrop)) ?? defaults.backdrop
        density = (try? c.decode(Density.self, forKey: .density)) ?? defaults.density
        every = (try? c.decode(Int.self, forKey: .every)) ?? defaults.every
        graphSeconds = (try? c.decode(Int.self, forKey: .graphSeconds)) ?? defaults.graphSeconds
        fullScreen = (try? c.decode(Bool.self, forKey: .fullScreen)) ?? defaults.fullScreen
        sidebar = (try? c.decode(Bool.self, forKey: .sidebar)) ?? defaults.sidebar
        gameStats = (try? c.decode(Bool.self, forKey: .gameStats)) ?? defaults.gameStats
        powerSeries = (try? c.decode([String].self, forKey: .powerSeries)) ?? defaults.powerSeries
    }

    static let defaultTiles: [Tile] = [
        Tile(kind: .cpu, size: .wide, visible: true),
        Tile(kind: .gpu, size: .wide, visible: true),
        Tile(kind: .power, size: .small, visible: true),
        Tile(kind: .memory, size: .small, visible: true),
        Tile(kind: .game, size: .wide, visible: true),
        Tile(kind: .network, size: .wide, visible: true),
        Tile(kind: .temps, size: .small, visible: true),
        Tile(kind: .disks, size: .small, visible: true),
        Tile(kind: .processes, size: .tall, visible: true),
        Tile(kind: .cores, size: .wide, visible: true),
        Tile(kind: .claude, size: .small, visible: true),
        Tile(kind: .system, size: .small, visible: true),
        Tile(kind: .battery, size: .small, visible: false),
        Tile(kind: .clock, size: .small, visible: false),
    ]

    /// Tiles added in later versions show up (hidden) in older saved layouts.
    mutating func normalize() {
        var seen = Set<TileKind>()
        tiles = tiles.filter { seen.insert($0.kind).inserted }
        for t in Self.defaultTiles where !seen.contains(t.kind) {
            tiles.append(Tile(kind: t.kind, size: t.size, visible: false))
        }
        every = [1, 2, 5].contains(every) ? every : 1
        graphSeconds = [60, 120, 300].contains(graphSeconds) ? graphSeconds : 120
        if SessionPalette.named(palette).id != palette { palette = SessionPalette.kingfisher.id }
        powerSeries = powerSeries.filter { PowerSeries(rawValue: $0) != nil }
    }
}

/// The session's settings, shared by the session window and its customise panel.
@MainActor @Observable
final class PCSessionStore {
    static let shared = PCSessionStore()
    private static let key = "pcSession.settings"

    var settings: PCSessionSettings {
        didSet { if settings != oldValue { save() } }
    }
    /// The customise panel is open (Esc closes it before leaving the session).
    var customizing = false
    var isFullScreen = false
    /// What the session shows: the overview, or one device in depth.
    var page: SessionPage = .overview
    /// Pages visited, for Back (and Esc).
    var trail: [SessionPage] = []
    /// What a page should open on arrival, such as one program on the Processes page.
    var focus: String?

    func open(_ next: SessionPage) {
        guard next != page else { return }
        if next == .overview {
            trail = []
            page = next
            return
        }
        trail.append(page)
        if trail.count > 20 { trail.removeFirst() }
        page = next
    }

    /// One step back. False when already on the overview.
    @discardableResult func back() -> Bool {
        focus = nil
        if let last = trail.popLast() {
            page = last
            return true
        }
        guard page != .overview else { return false }
        page = .overview
        return true
    }

    private init() {
        var loaded = PCSessionSettings()
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode(PCSessionSettings.self, from: data) {
            loaded = decoded
        }
        loaded.normalize()
        settings = loaded
    }

    var palette: SessionPalette { SessionPalette.named(settings.palette) }

    func reset() { settings = PCSessionSettings() }

    func move(_ kind: PCSessionSettings.TileKind, by offset: Int) {
        guard let i = settings.tiles.firstIndex(where: { $0.kind == kind }) else { return }
        let j = i + offset
        guard settings.tiles.indices.contains(j) else { return }
        settings.tiles.swapAt(i, j)
    }

    func binding(_ kind: PCSessionSettings.TileKind) -> Binding<PCSessionSettings.Tile> {
        Binding(get: { self.settings.tiles.first { $0.kind == kind } ?? PCSessionSettings.Tile(kind: kind, size: .small, visible: false) },
                set: { new in
                    if let i = self.settings.tiles.firstIndex(where: { $0.kind == kind }) { self.settings.tiles[i] = new }
                })
    }

    private func save() {
        if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}

/// Colours of the session. Kingfisher is Halcyon's own: the night sky, the bird's blue wing,
/// its cyan flash and the ember of its breast.
struct SessionPalette: Identifiable, Equatable {
    let id: String
    let name: String
    let sky: [Color]        // top to bottom
    let primary: Color      // CPU, the brand accent
    let secondary: Color    // GPU
    let tertiary: Color     // memory
    let warm: Color         // power, upload
    let cool: Color         // download, disks
    let text: Color
    let muted: Color

    static func == (a: SessionPalette, b: SessionPalette) -> Bool { a.id == b.id }

    // Display P3: on a Mac's wide-gamut screen these go beyond what sRGB can show.
    static let kingfisher = SessionPalette(
        id: "kingfisher", name: "Kingfisher",
        sky: [Color(p3: 0x040817), Color(p3: 0x0A1533), Color(p3: 0x10204E)],
        primary: Color(p3: 0x1FD3FF), secondary: Color(p3: 0x8C6BFF), tertiary: Color(p3: 0x1FE6A8),
        warm: Color(p3: 0xFF7A1A), cool: Color(p3: 0x2E7BFF),
        text: Color(p3: 0xEEF3FF), muted: Color(p3: 0x9FB0CF))

    static let aurora = SessionPalette(
        id: "aurora", name: "Aurora",
        sky: [Color(p3: 0x010F0E), Color(p3: 0x051F1F), Color(p3: 0x0B2A3D)],
        primary: Color(p3: 0x3DFFA6), secondary: Color(p3: 0xB27BFF), tertiary: Color(p3: 0x33CCFF),
        warm: Color(p3: 0xFFD03D), cool: Color(p3: 0x1FF0DC),
        text: Color(p3: 0xEFFFF8), muted: Color(p3: 0x98C3B6))

    static let ember = SessionPalette(
        id: "ember", name: "Ember",
        sky: [Color(p3: 0x0F0505), Color(p3: 0x1F0A07), Color(p3: 0x30110A)],
        primary: Color(p3: 0xFF7A14), secondary: Color(p3: 0xFF3D6E), tertiary: Color(p3: 0xFFC22E),
        warm: Color(p3: 0xFF4A24), cool: Color(p3: 0x4AAEFF),
        text: Color(p3: 0xFFF3EA), muted: Color(p3: 0xD1A894))

    static let mono = SessionPalette(
        id: "mono", name: "Mono",
        sky: [Color(hex: 0x000000), Color(hex: 0x060606), Color(hex: 0x0C0C0C)],
        primary: Color(hex: 0xF2F2F2), secondary: Color(hex: 0xBDBDBD), tertiary: Color(hex: 0x9E9E9E),
        warm: Color(hex: 0xFFFFFF), cool: Color(hex: 0xCFCFCF),
        text: Color(hex: 0xFFFFFF), muted: Color(hex: 0x8A8A8A))

    static let all = [kingfisher, aurora, ember, mono]
    static func named(_ id: String) -> SessionPalette { all.first { $0.id == id } ?? kingfisher }
}

/// Where the session is: the overview, or one device in depth. Pages can go one level deeper
/// (a core, a sensor, a program), which the page keeps itself.
enum SessionPage: Hashable {
    case overview, cpu, gpu, memory, disk(Int), network, power, sensors, game, processes, claude, system

    var title: String {
        switch self {
        case .overview: return "Overview"
        case .cpu: return "Processor"
        case .gpu: return "Graphics"
        case .memory: return "Memory"
        case let .disk(i): return "Disk \(i)"
        case .network: return "Network"
        case .power: return "Power"
        case .sensors: return "Temperatures and fans"
        case .game: return "Game"
        case .processes: return "Processes"
        case .claude: return "Claude"
        case .system: return "This PC"
        }
    }

    /// "cpu", "disk-1": for the screenshot hooks.
    init?(debugName: String) {
        if debugName.hasPrefix("disk-"), let i = Int(debugName.dropFirst(5)) {
            self = .disk(i)
            return
        }
        let all: [SessionPage] = [.overview, .cpu, .gpu, .memory, .network, .power, .sensors, .game, .processes,
                                  .claude, .system]
        guard let page = all.first(where: { "\($0)" == debugName }) else { return nil }
        self = page
    }
}

extension PCSessionSettings.TileKind {
    /// The page a tile opens.
    var page: SessionPage {
        switch self {
        case .cpu, .cores: return .cpu
        case .gpu: return .gpu
        case .power, .battery: return .power
        case .memory: return .memory
        case .network: return .network
        case .disks: return .disk(0)
        case .temps: return .sensors
        case .processes: return .processes
        case .game: return .game
        case .claude: return .claude
        case .system, .clock: return .system
        }
    }
}

extension Color {
    /// A colour in Display P3, the wide gamut of a Mac's screen.
    init(p3 hex: UInt32) {
        self.init(.displayP3, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }

    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}
