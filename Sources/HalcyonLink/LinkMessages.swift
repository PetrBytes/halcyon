import Foundation

// Wire messages. Every frame is one JSON object with a type in "t". Before the handshake
// completes only the hello and pairing messages are accepted; after it, everything is
// encrypted. Unknown types and fields are ignored, so either side can add things later.
// The PC can only ever send data: nothing it sends makes the Mac run code, open files
// or URLs. The Mac's commands are a fixed list (volumes, mutes, default device).

// MARK: Handshake (plaintext)

struct Hello: Codable {
    var t = "hello"
    var v = LinkCrypto.protocolVersion
    /// Static identity public key (base64 X9.63).
    var id: String
    /// Ephemeral public key for this session (base64 X9.63).
    var e: String
}

struct PairHello: Codable {
    var t = "pair-hello"
    var v = LinkCrypto.protocolVersion
    var id: String
    var name: String
}

struct PairCommit: Codable {
    var t = "pair-commit"
    var id: String
    var name: String
    /// HMAC-SHA256(key: PC nonce, PKpc ‖ PKmac), base64.
    var c: String
}

struct PairNonce: Codable {
    var t = "pair-nonce"
    var n: String
}

/// Sent by the PC once the person typed the code there, then by the Mac in return.
struct PairConfirm: Codable {
    var t = "pair-confirm"
    /// HMAC-SHA256(key: pairing transcript, label ‖ secret digits), base64.
    var m: String
}

/// Just the type, and the reason on `error` and `pair-cancel`. `message` is never shown:
/// before the session is authenticated the Mac only trusts the fixed `code` values.
struct Bare: Codable {
    var t: String
    var code: String?
    var message: String?
}

// MARK: Session (encrypted)

/// What the Mac wants streamed. The PC samples only what is subscribed.
public struct Subscription: Codable, Equatable, Sendable {
    var t = "sub"
    public var stats = false
    public var procs = false
    public var audio = false
    /// Live audio meters (~20 Hz). Only while a mixer is on screen.
    public var levels = false

    public init(stats: Bool = false, procs: Bool = false, audio: Bool = false, levels: Bool = false) {
        self.stats = stats
        self.procs = procs
        self.audio = audio
        self.levels = levels
    }

    var isEmpty: Bool { !stats && !procs && !audio && !levels }
}

public struct PCInfo: Codable, Equatable, Sendable {
    public var host: String?
    public var os: String?
    public var cpu: String?
    public var cores: Int?
    public var gpu: String?
    public var ram: UInt64?
    public var vram: UInt64?
}

public struct PCStats: Codable, Equatable, Sendable {
    /// CPU usage 0...1 and per logical core.
    public var cpu: Double?
    public var cores: [Double]?
    public var cpuMHz: Double?
    public var cpuTemp: Double?
    public var cpuPower: Double?
    public var gpu: Double?
    public var gpuTemp: Double?
    public var gpuMHz: Double?
    public var gpuPower: Double?
    public var gpuFan: Double?
    public var vramUsed: UInt64?
    public var vramTotal: UInt64?
    public var ramUsed: UInt64?
    public var ramTotal: UInt64?
    /// Bytes per second.
    public var netRx: Double?
    public var netTx: Double?
    public var diskRead: Double?
    public var diskWrite: Double?
    public var uptime: Double?
    public var drives: [PCDrive]?
}

public struct PCDrive: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var used: UInt64
    public var total: UInt64
    public var id: String { name }
}

public struct PCProcess: Codable, Equatable, Sendable, Identifiable {
    public var pid: Int
    public var name: String
    /// 0...1 of the whole machine.
    public var cpu: Double
    /// Bytes.
    public var mem: UInt64
    public var gpu: Double?
    public var id: Int { pid }
}

public struct PCAudioDevice: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var volume: Double
    public var muted: Bool
    public var isDefault: Bool?

    enum CodingKeys: String, CodingKey {
        case id, name, volume, muted
        case isDefault = "default"
    }
}

public struct PCAudioSession: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    /// Device the session plays on.
    public var dev: String?
    public var name: String
    public var pid: Int?
    public var volume: Double
    public var muted: Bool
    /// Small PNG of the app icon, base64 (sent once per session).
    public var icon: String?
}

public struct SonarChannel: Codable, Equatable, Sendable, Identifiable {
    /// master, game, chatRender, media, aux, chatCapture
    public var id: String
    public var volume: Double
    public var muted: Bool

    public var title: String {
        switch id {
        case "master": return "Master"
        case "game": return "Game"
        case "chatRender": return "Chat"
        case "media": return "Media"
        case "aux": return "Aux"
        case "chatCapture": return "Mic"
        default: return id.prefix(1).uppercased() + id.dropFirst()
        }
    }

    public var symbol: String {
        switch id {
        case "master": return "speaker.wave.3.fill"
        case "game": return "gamecontroller.fill"
        case "chatRender": return "bubble.left.and.bubble.right.fill"
        case "media": return "music.note"
        case "aux": return "slider.horizontal.3"
        case "chatCapture": return "mic.fill"
        default: return "waveform"
        }
    }
}

public struct SonarState: Codable, Equatable, Sendable {
    /// "classic" or "stream"
    public var mode: String?
    public var channels: [SonarChannel]
    /// -1 (all game) ... 1 (all chat), nil if ChatMix is unavailable.
    public var chatMix: Double?
}

public struct PCAudio: Codable, Equatable, Sendable {
    public var devices: [PCAudioDevice]
    public var sessions: [PCAudioSession]
    public var sonar: SonarState?
}

/// Live peak levels, 0...1, by session and device id.
public struct PCLevels: Codable, Equatable, Sendable {
    public var s: [String: Double]?
    public var d: [String: Double]?
}

struct ProcessList: Codable {
    var list: [PCProcess]
}

/// One command from the Mac. Only these targets exist; the PC ignores anything else.
public struct SetCommand: Codable, Equatable, Sendable {
    var t = "set"
    /// "session", "device", "sonar" or "chatmix"
    public var target: String
    public var id: String?
    public var volume: Double?
    public var muted: Bool?
    public var value: Double?
    /// Make this device the default output.
    public var makeDefault: Bool?

    enum CodingKeys: String, CodingKey {
        case t, target, id, volume, muted, value
        case makeDefault = "default"
    }
}

/// Decoding helpers with friendly errors.
enum Wire {
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes]
        return e
    }()

    static func type(of frame: Data) throws -> String {
        guard let bare = try? JSONDecoder().decode(Bare.self, from: frame) else { throw LinkError.badFrame }
        return bare.t
    }

    static func decode<T: Decodable>(_ type: T.Type, _ frame: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: frame) } catch { throw LinkError.badFrame }
    }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        try encoder.encode(value)
    }

    static func base64(_ text: String, expect count: Int? = nil) throws -> Data {
        guard let data = Data(base64Encoded: text), count == nil || data.count == count else { throw LinkError.badFrame }
        return data
    }
}
