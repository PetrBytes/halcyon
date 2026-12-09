import Foundation

// Wire messages. Every frame is one JSON object with a type in "t". Before the handshake
// completes only the hello and pairing messages are accepted; after it, everything is
// encrypted. Unknown types and fields are ignored, so either side can add things later.
// The PC can only ever send data: nothing it sends makes the Mac run code, open files
// or URLs. The Mac only watches: it has no commands for the PC at all.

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
    /// Claude Code usage on the PC. The PC only sends it when its owner turned sharing on.
    public var claude = false
    /// The frame rate of the game in front. The PC only listens for frames while asked.
    public var game = false
    /// Seconds between stats messages (1...10). Processes come half as often.
    public var every = 1

    public init(stats: Bool = false, procs: Bool = false, claude: Bool = false, game: Bool = false, every: Int = 1) {
        self.stats = stats
        self.procs = procs
        self.claude = claude
        self.game = game
        self.every = min(max(every, 1), 10)
    }

    var isEmpty: Bool { !stats && !procs && !claude && !game }
}

public struct PCInfo: Codable, Equatable, Sendable {
    public var host: String?
    public var os: String?
    public var cpu: String?
    public var cores: Int?
    public var gpu: String?
    public var ram: UInt64?
    public var vram: UInt64?
    public var cpuBaseMHz: Double?
    public var physicalCores: Int?
    public var sockets: Int?
    /// Cache sizes in bytes, all caches of a level added together.
    public var l1: UInt64?
    public var l2: UInt64?
    public var l3: UInt64?
    public var virtualization: Bool?
    /// MT/s as configured, e.g. 6000.
    public var ramSpeed: Int?
    public var ramType: String?
    public var ramForm: String?
    public var ramSlots: Int?
    public var ramSlotsUsed: Int?
    public var disks: [PCDiskInfo]?

    public init(host: String? = nil, os: String? = nil, cpu: String? = nil, cores: Int? = nil, gpu: String? = nil,
                ram: UInt64? = nil, vram: UInt64? = nil) {
        self.host = host
        self.os = os
        self.cpu = cpu
        self.cores = cores
        self.gpu = gpu
        self.ram = ram
        self.vram = vram
    }

    public func disk(_ index: Int) -> PCDiskInfo? { disks?.first { $0.i == index } }
}

/// A physical disk, as the PC describes it once.
public struct PCDiskInfo: Codable, Equatable, Sendable, Identifiable {
    public var i: Int
    public var model: String?
    /// "NVMe", "SATA", "USB" ...
    public var bus: String?
    public var ssd: Bool?
    public var size: UInt64?
    public var id: Int { i }

    public init(i: Int, model: String?, bus: String?, ssd: Bool?, size: UInt64?) {
        self.i = i
        self.model = model
        self.bus = bus
        self.ssd = ssd
        self.size = size
    }

    public var kind: String {
        let type = ssd == true ? "SSD" : (ssd == false ? "HDD" : "Disk")
        if let bus, !bus.isEmpty, bus != "NVMe" || ssd != true { return "\(bus) \(type)" }
        return bus == "NVMe" ? "NVMe SSD" : type
    }
}

/// One temperature (°C) or fan (RPM) reading.
public struct PCSensor: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case cpu = "c", gpu = "g", disk = "d", board = "b", other = "o" }
    public var n: String
    public var k: String?
    public var v: Double
    public var id: String { n }
    public var kind: Kind { Kind(rawValue: k ?? "o") ?? .other }

    public init(n: String, k: String?, v: Double) {
        self.n = n
        self.k = k
        self.v = v
    }
}

/// One physical disk's activity: bytes per second, and how busy it is (0...1).
public struct PCDiskIO: Codable, Equatable, Sendable, Identifiable {
    public var i: Int
    public var letters: String?
    public var r: Double
    public var w: Double
    public var a: Double
    public var temp: Double?
    public var id: Int { i }

    public init(i: Int, letters: String?, r: Double, w: Double, a: Double, temp: Double?) {
        self.i = i
        self.letters = letters
        self.r = r
        self.w = w
        self.a = a
        self.temp = temp
    }
}

/// One network adapter: bytes per second, link speed in bits per second.
public struct PCNetIO: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    /// "w" Wi-Fi, "e" Ethernet, "o" other
    public var kind: String?
    public var rx: Double
    public var tx: Double
    public var speed: UInt64?
    public var ip: String?
    public var id: String { name }

    public init(name: String, kind: String?, rx: Double, tx: Double, speed: UInt64?, ip: String?) {
        self.name = name
        self.kind = kind
        self.rx = rx
        self.tx = tx
        self.speed = speed
        self.ip = ip
    }

    public var symbol: String { kind == "w" ? "wifi" : (kind == "e" ? "cable.connector" : "network") }
}

/// The game in front on the PC (docs/PC_LINK.md, `game`).
public struct PCGame: Codable, Equatable, Sendable {
    public struct Last: Codable, Equatable, Sendable {
        public var name: String
        public var since: Double?
        public var until: Double?
        public var avg: Double?
        public var low1: Double?
    }

    /// "off", "denied", "failed", "idle" or "playing".
    public var state: String
    public var name: String?
    public var exe: String?
    public var pid: Int?
    public var api: String?
    public var fps: Double?
    public var avg: Double?
    public var low1: Double?
    public var low01: Double?
    /// Average and longest frame of the last second, milliseconds.
    public var ft: Double?
    public var ftMax: Double?
    public var stutters: Int?
    public var frames: UInt64?
    /// When the game's process started, Unix seconds.
    public var since: Double?
    public var last: Last?

    public init(state: String) { self.state = state }

    public var isPlaying: Bool { state == "playing" }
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
    public var processes: Int?
    public var threads: Int?
    public var handles: Int?
    public var commit: UInt64?
    public var commitLimit: UInt64?
    public var cached: UInt64?
    public var pagedPool: UInt64?
    public var nonpagedPool: UInt64?
    public var gpuMemMHz: Double?
    /// 0...1: the memory controller, the video encoder and decoder.
    public var gpuMemBusy: Double?
    public var gpuEnc: Double?
    public var gpuDec: Double?
    public var gpuPowerLimit: Double?
    public var temps: [PCSensor]?
    public var fans: [PCSensor]?
    public var disks: [PCDiskIO]?
    public var nets: [PCNetIO]?
    /// Every part's power, measured or estimated (newer versions of Halcyon Link).
    public var power: PCPower?
    /// Energy used since the PC started or woke (newer versions of Halcyon Link).
    public var energy: PCEnergy?

    public init() {}

    /// The whole system's draw: every part, measured or estimated, when the PC sends them;
    /// else what it measures for the whole system; else the CPU package plus the GPU board.
    public var totalPower: Double? {
        if let p = power { return p.total }
        if let w = sysPower { return w }
        switch (cpuPower, gpuPower) {
        case let (c?, g?): return c + g
        case let (c?, nil): return c
        case let (nil, g?): return g
        default: return nil
        }
    }
}

/// Every part's power. Estimates (`e`) come from typical figures for the part, never a reading.
public struct PCPower: Codable, Equatable, Sendable {
    public struct Part: Codable, Equatable, Sendable, Identifiable {
        /// "CPU", "Memory", "Power supply loss"...
        public var n: String
        /// cpu gpu mem disk fan board psu rest
        public var k: String
        public var w: Double
        public var e: Bool?
        public var id: String { k }
        public var isEstimate: Bool { e == true }

        public init(n: String, k: String, w: Double, e: Bool? = nil) {
            self.n = n
            self.k = k
            self.w = w
            self.e = e
        }
    }

    public var total: Double
    /// The total includes an estimate.
    public var est: Bool?
    /// Where the total comes from: "psu" (the power supply's own reading), "battery", "psys"
    /// (the platform's meter) or "parts" (added up).
    public var src: String?
    public var parts: [Part]

    public init(total: Double, est: Bool?, src: String?, parts: [Part]) {
        self.total = total
        self.est = est
        self.src = src
        self.parts = parts
    }

    public var isEstimate: Bool { est == true }
}

/// Watt-hours since the PC started (`from` "boot"), woke ("wake") or Halcyon Link started ("start").
public struct PCEnergy: Codable, Equatable, Sendable {
    public var wh: Double
    public var peak: Double?
    /// Unix seconds.
    public var since: Double
    public var from: String
    public var est: Bool?

    public init(wh: Double, peak: Double?, since: Double, from: String, est: Bool?) {
        self.wh = wh
        self.peak = peak
        self.since = since
        self.from = from
        self.est = est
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
