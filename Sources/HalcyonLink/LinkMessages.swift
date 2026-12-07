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
    /// Claude Code usage on the PC. The PC only sends it when its owner turned sharing on.
    public var claude = false
    /// Seconds between stats messages (1...10). Processes come half as often.
    public var every = 1

    public init(stats: Bool = false, procs: Bool = false, audio: Bool = false, levels: Bool = false,
                claude: Bool = false, every: Int = 1) {
        self.stats = stats
        self.procs = procs
        self.audio = audio
        self.levels = levels
        self.claude = claude
        self.every = min(max(every, 1), 10)
    }

    var isEmpty: Bool { !stats && !procs && !audio && !levels && !claude }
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
    /// Watts: the whole system (Energy Meter PSYS or Power Meter), where the PC reports it.
    public var sysPower: Double?
    /// °C: the hottest ACPI thermal zone (often the board, not the CPU die).
    public var sysTemp: Double?
    /// 0...1, only on PCs with a battery.
    public var battery: Double?
    public var charging: Bool?
    /// Watts into (+) or out of (-) the battery.
    public var batteryRate: Double?
    public var onAC: Bool?

    public init() {}

    /// Everything the PC draws that it can measure: the whole system when it reports that,
    /// else the CPU package plus the GPU board.
    public var totalPower: Double? {
        if let w = sysPower { return w }
        switch (cpuPower, gpuPower) {
        case let (c?, g?): return c + g
        case let (c?, nil): return c
        case let (nil, g?): return g
        default: return nil
        }
    }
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

/// The PC's Claude Code usage (docs/PC_LINK.md, `claude`). Token counts only: the PC never
/// sends prompts, replies or paths.
public struct PCClaudeUsage: Codable, Equatable, Sendable {
    public struct Tokens: Codable, Equatable, Sendable {
        public var i: Int?
        public var o: Int?
        public var w5: Int?
        public var w1: Int?
        public var r: Int?
    }

    /// Tokens of one model on one day (`d`, YYYYMMDD in the PC's time) or in one hour (`h`,
    /// hours since 1970).
    public struct Bucket: Codable, Equatable, Sendable {
        public var d: Int?
        public var h: Int?
        public var m: String
        public var i: Int?
        public var o: Int?
        public var w5: Int?
        public var w1: Int?
        public var r: Int?
        public var n: Int?
    }

    public struct Session: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        /// Project folder name.
        public var p: String?
        public var m: String?
        /// Started and last active, Unix seconds.
        public var s: Double?
        public var l: Double?
        /// The last reply finished: Claude is waiting for the person.
        public var w: Bool?
        public var i: Int?
        public var o: Int?
        public var w5: Int?
        public var w1: Int?
        public var r: Int?
        public var n: Int?
    }

    public struct Window: Codable, Equatable, Sendable {
        /// Percent used, 0...100.
        public var p: Double
        /// Resets at, Unix seconds.
        public var r: Double?
    }

    public struct Limits: Codable, Equatable, Sendable {
        public var five: Window?
        public var week: Window?
        public var at: Double?
    }

    /// False when the PC's owner hasn't turned sharing on in Halcyon Link.
    public var shared: Bool
    /// Claude Code has transcripts on the PC.
    public var has: Bool?
    /// The PC's status line is connected (plan limits).
    public var hook: Bool?
    public var days: [Bucket]?
    public var hours: [Bucket]?
    public var sessions: [Session]?
    public var limits: Limits?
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
