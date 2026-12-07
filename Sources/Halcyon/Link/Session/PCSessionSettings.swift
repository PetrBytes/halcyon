import Foundation
import Observation
import SwiftUI

/// What the PC session shows and how it looks. Everything the person can customise lives
/// here, saved as one JSON value in UserDefaults (`pcSession.settings`).
struct PCSessionSettings: Codable, Equatable {
    enum TileKind: String, Codable, CaseIterable, Identifiable {
        case cpu, gpu, power, memory, network, disks, temps, cores, processes, mixer, claude, system, battery, clock
        var id: String { rawValue }

        var title: String {
            switch self {
            case .cpu: return "CPU"
            case .gpu: return "GPU"
            case .power: return "Power draw"
            case .memory: return "Memory"
            case .network: return "Network"
            case .disks: return "Disks"
            case .temps: return "Temperatures"
            case .cores: return "Cores"
            case .processes: return "Processes"
            case .mixer: return "Volume mixer"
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
            case .mixer: return "slider.vertical.3"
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
    /// Live audio meters in the mixer (about 20 small messages a second).
    var liveMeters = false
    /// How much history the graphs show, in seconds.
    var graphSeconds: Int = 120
    /// Opens in full screen (otherwise in a window).
    var fullScreen = true

    static let defaultTiles: [Tile] = [
        Tile(kind: .cpu, size: .wide, visible: true),
        Tile(kind: .gpu, size: .wide, visible: true),
        Tile(kind: .power, size: .small, visible: true),
        Tile(kind: .memory, size: .small, visible: true),
        Tile(kind: .network, size: .wide, visible: true),
        Tile(kind: .temps, size: .small, visible: true),
        Tile(kind: .disks, size: .small, visible: true),
        Tile(kind: .mixer, size: .tall, visible: true),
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

    static let kingfisher = SessionPalette(
        id: "kingfisher", name: "Kingfisher",
        sky: [Color(hex: 0x050A16), Color(hex: 0x0B1630), Color(hex: 0x102247)],
        primary: Color(hex: 0x37D4FF), secondary: Color(hex: 0x8F7BFF), tertiary: Color(hex: 0x3BE0B0),
        warm: Color(hex: 0xFF8A2B), cool: Color(hex: 0x2F8CFF),
        text: Color(hex: 0xEEF3FF), muted: Color(hex: 0x9FB0CF))

    static let aurora = SessionPalette(
        id: "aurora", name: "Aurora",
        sky: [Color(hex: 0x02100F), Color(hex: 0x06201F), Color(hex: 0x0D2B3A)],
        primary: Color(hex: 0x5CF2B0), secondary: Color(hex: 0xB28CFF), tertiary: Color(hex: 0x4FD1FF),
        warm: Color(hex: 0xFFD166), cool: Color(hex: 0x38E8D8),
        text: Color(hex: 0xEFFFF8), muted: Color(hex: 0x98C3B6))

    static let ember = SessionPalette(
        id: "ember", name: "Ember",
        sky: [Color(hex: 0x0F0605), Color(hex: 0x1E0B08), Color(hex: 0x2E120B)],
        primary: Color(hex: 0xFF8A2B), secondary: Color(hex: 0xFF4F7B), tertiary: Color(hex: 0xFFC145),
        warm: Color(hex: 0xFF5A36), cool: Color(hex: 0x5AB8FF),
        text: Color(hex: 0xFFF3EA), muted: Color(hex: 0xD1A894))

    static let mono = SessionPalette(
        id: "mono", name: "Mono",
        sky: [Color(hex: 0x000000), Color(hex: 0x060606), Color(hex: 0x0C0C0C)],
        primary: Color(hex: 0xF2F2F2), secondary: Color(hex: 0xBDBDBD), tertiary: Color(hex: 0x9E9E9E),
        warm: Color(hex: 0xFFFFFF), cool: Color(hex: 0xCFCFCF),
        text: Color(hex: 0xFFFFFF), muted: Color(hex: 0x8A8A8A))

    static let all = [kingfisher, aurora, ember, mono]
    static func named(_ id: String) -> SessionPalette { all.first { $0.id == id } ?? kingfisher }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}
