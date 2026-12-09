import CryptoKit
import Foundation
import Network
import Observation
import SystemConfiguration
import SystemMetrics

/// The Mac's side of the PC link: pairing, the encrypted session, and the PC's live state.
///
/// Demand-driven like the local monitors: views call `demand(_:)` in `.task { }` with the
/// streams they show. With nothing on screen there is no connection at all; the PC only
/// samples what is subscribed, and listens for game frames only while asked.
@MainActor @Observable
public final class LinkSession {
    public static let shared = LinkSession()

    public enum Phase: Equatable, Sendable {
        case idle
        case notPaired
        case connecting(String)
        case connected
        case failed(String)
    }

    public enum Pairing: Equatable, Sendable {
        case none
        case connecting(String)
        /// Showing the 12-digit `code` for the person to type into Halcyon Link on the PC.
        case showCode(code: String, pcName: String)
        case done(String)
        case failed(String)
    }

    public private(set) var phase: Phase = .idle
    public private(set) var pairing: Pairing = .none
    public private(set) var pcs: [PairedPC] = []
    public private(set) var activePC: PairedPC?

    public private(set) var info: PCInfo?
    public private(set) var stats: PCStats?
    public private(set) var processes: [PCProcess] = []
    /// The game in front on the PC, while something asks for it.
    public private(set) var game: PCGame?
    public private(set) var latency: Double?
    public private(set) var history = PCHistory()
    /// The PC's Claude Code usage, while something asks for it and the PC shares it.
    public private(set) var claude: PCClaudeUsage?
    /// What the link carries from the PC, bytes per second (averaged over a few seconds).
    public private(set) var bandwidth: Double?
    /// Seconds between stats right now (the smallest any view asked for).
    public var streamInterval: Int { wanted.every }
    /// Showing made-up figures (no PC): CI screenshots and the session preview.
    public private(set) var isDemo = false
    /// Called whenever `claude` changes, for code outside SwiftUI (the Claude widget's totals).
    @ObservationIgnored public var onClaudeUsage: (@MainActor (PCClaudeUsage?) -> Void)?

    @ObservationIgnored private var counts = [0, 0, 0, 0]   // stats, procs, claude, game
    /// How many demands ask for each stats interval (seconds).
    @ObservationIgnored private var intervals: [Int: Int] = [:]
    @ObservationIgnored private var bytesSince = 0
    @ObservationIgnored private var bytesWindowStart = Date()
    @ObservationIgnored private var demoTimer: Timer?
    @ObservationIgnored private var demoTick = 0
    @ObservationIgnored private var demoStarted: Double = 0
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var pairTask: Task<Void, Never>?
    @ObservationIgnored private var idleDisconnect: DispatchWorkItem?
    @ObservationIgnored private var link: ActiveLink?
    @ObservationIgnored private var runGeneration = 0
    @ObservationIgnored private var sentSubscription: Subscription?
    @ObservationIgnored private var pairConnection: FramedConnection?
    @ObservationIgnored private var pairAttempt = 0
    @ObservationIgnored private var loadedPCs = false
    private let keys = LinkKeyStore.shared

    /// One live session: its connection and cipher. Replaced wholesale on reconnect, so a
    /// session that is winding down can never touch the next one's state.
    private final class ActiveLink {
        let connection: FramedConnection
        var cipher: FrameCipher?
        init(_ connection: FramedConnection) { self.connection = connection }
    }

    private init() {}

    // MARK: Demand

    /// Keeps the link up and these streams flowing while the calling task runs.
    public func demand(_ streams: Subscription) async {
        adjust(streams, by: 1)
        defer { adjust(streams, by: -1) }
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
    }

    private var wanted: Subscription {
        let every = intervals.filter { $0.value > 0 }.keys.min() ?? 1
        return Subscription(stats: counts[0] > 0, procs: counts[1] > 0, claude: counts[2] > 0, game: counts[3] > 0,
                            every: every)
    }

    private func adjust(_ s: Subscription, by delta: Int) {
        if s.stats { counts[0] += delta }
        if s.procs { counts[1] += delta }
        if s.claude { counts[2] += delta }
        if s.game { counts[3] += delta }
        if s.stats || s.procs { intervals[s.every, default: 0] += delta }
        if s.claude, counts[2] == 0 { setClaude(nil) }
        if s.game, counts[3] == 0, !isDemo { game = nil }
        loadPCsIfNeeded()
        if isDemo {
            if !wanted.isEmpty { phase = .connected }
            return
        }
        let w = wanted
        if w.isEmpty {
            // Keep the link a little while so switching views doesn't reconnect.
            let work = DispatchWorkItem { MainActor.assumeIsolated { LinkSession.shared.disconnectIfIdle() } }
            idleDisconnect?.cancel()
            idleDisconnect = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: work)
        } else {
            idleDisconnect?.cancel()
            idleDisconnect = nil
            ensureRunning()
            sendSubscriptionIfNeeded()
        }
    }

    private func disconnectIfIdle() {
        guard wanted.isEmpty else { return }
        stopLoop()
        if case .connected = phase { phase = .idle } else if case .connecting = phase { phase = .idle }
    }

    // MARK: Paired PCs

    private func loadPCsIfNeeded() {
        guard !loadedPCs else { return }
        loadedPCs = true
        reloadPCs()
    }

    private func reloadPCs() {
        pcs = keys.pairedPCs().sorted { $0.pairedAt > $1.pairedAt }
        let selected = UserDefaults.standard.string(forKey: "link.activePC")
        activePC = pcs.first { $0.fingerprint == selected } ?? pcs.first
        if activePC == nil {
            phase = .notPaired
        } else if phase == .notPaired {
            phase = .idle
        }
    }

    public func select(_ pc: PairedPC) {
        guard pc != activePC else { return }
        UserDefaults.standard.set(pc.fingerprint, forKey: "link.activePC")
        activePC = pc
        restart()
    }

    /// Revokes a PC. It can't connect again without pairing.
    public func forget(_ pc: PairedPC) {
        try? keys.forgetPC(pc.fingerprint)
        if activePC?.fingerprint == pc.fingerprint {
            stopLoop()
            clearState()
            phase = .idle
        }
        reloadPCs()
        restart()
    }

    private func restart() {
        stopLoop()
        if !wanted.isEmpty { ensureRunning() }
    }

    private func stopLoop() {
        runGeneration += 1
        runTask?.cancel()
        runTask = nil
        link?.connection.close()
        link = nil
        sentSubscription = nil
    }

    // MARK: Connection loop

    private func ensureRunning() {
        guard runTask == nil, !isDemo else { return }
        runGeneration += 1
        let generation = runGeneration
        runTask = Task { await self.runLoop(generation) }
    }

    private func runLoop(_ generation: Int) async {
        var failures = 0
        func current() -> Bool { generation == runGeneration && !Task.isCancelled }
        while current(), !wanted.isEmpty {
            guard let pc = activePC else {
                phase = .notPaired
                break
            }
            phase = .connecting(pc.name)
            do {
                try await runSession(pc)
                failures = 0
            } catch is CancellationError {
                break
            } catch {
                guard current() else { break }
                failures += 1
                phase = .failed(Self.describe(error, pc: pc))
            }
            guard current(), !wanted.isEmpty else { break }
            // Back off: 1, 2, 4 … 30 s.
            let delay = min(30, 1 << min(failures, 5))
            try? await Task.sleep(for: .seconds(delay))
        }
        if generation == runGeneration {
            runTask = nil
            if case .connected = phase { phase = .idle }
        }
    }

    private static func describe(_ error: Error, pc: PairedPC) -> String {
        if let e = error as? LinkError {
            switch e {
            case .timeout, .closed: return "Can't reach \(pc.name). Make sure Halcyon Link is running on it and both are on the same network."
            default: return e.description
            }
        }
        if let e = error as? NWError {
            switch e {
            case .posix(.ECONNREFUSED): return "\(pc.name) refused the connection. Is Halcyon Link running?"
            case .posix(.EHOSTUNREACH), .posix(.ENETUNREACH), .posix(.ETIMEDOUT):
                return "Can't reach \(pc.name) on this network."
            default: return "Connection problem: \(e.localizedDescription)"
            }
        }
        return error.localizedDescription
    }

    private func endpoint(for pc: PairedPC) async throws -> NWEndpoint {
        if let found = await LinkDiscovery.shared.endpoint(for: pc.fingerprint, timeout: 2.5) { return found }
        if let host = pc.lastHost, let port = pc.lastPort, let p = NWEndpoint.Port(rawValue: port) {
            return .hostPort(host: NWEndpoint.Host(host), port: p)
        }
        throw LinkError.timeout
    }

    /// One authenticated session, until it ends. Nothing but the hello is sent before the
    /// PC has proven it holds the paired key, and nothing it sends is trusted before that.
    private func runSession(_ pc: PairedPC) async throws {
        let conn = FramedConnection(endpoint: try await endpoint(for: pc))
        let session = ActiveLink(conn)
        link = session
        defer {
            conn.close()
            if link === session {
                link = nil
                sentSubscription = nil
            }
        }
        try await conn.open()
        try Task.checkCancellation()

        let identity = try keys.identity()
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let macStatic = identity.publicKeyData
        let macEphemeral = ephemeral.publicKey.x963Representation
        try await conn.send(Wire.encode(Hello(id: macStatic.base64EncodedString(),
                                              e: macEphemeral.base64EncodedString())))

        let reply = try await conn.receive(timeout: 8)
        switch try Wire.type(of: reply) {
        case "hello": break
        case "error":
            // Nothing is authenticated yet, so only the fixed codes are believed, never free text.
            switch try Wire.decode(Bare.self, reply).code {
            case "unknown-device":
                throw LinkError.rejected("\(pc.name) doesn't know this Mac any more. Forget it here and pair again.")
            case "version":
                throw LinkError.rejected("\(pc.name) runs a different version of Halcyon Link. Update both apps.")
            default:
                throw LinkError.rejected("\(pc.name) refused the connection.")
            }
        default: throw LinkError.badFrame
        }
        let hello = try Wire.decode(Hello.self, reply)
        let pcStatic = try Wire.base64(hello.id, expect: 65)
        let pcEphemeral = try Wire.base64(hello.e, expect: 65)
        guard pcStatic == pc.publicKey else { throw LinkError.identityMismatch }
        guard hello.v == LinkCrypto.protocolVersion else {
            throw LinkError.rejected("\(pc.name) runs a different version of Halcyon Link. Update both apps.")
        }
        let pcStaticKey = try P256.KeyAgreement.PublicKey(x963Representation: pcStatic)
        let pcEphemeralKey = try P256.KeyAgreement.PublicKey(x963Representation: pcEphemeral)

        let ee = LinkCrypto.raw(try ephemeral.sharedSecretFromKeyAgreement(with: pcEphemeralKey))
        let es = LinkCrypto.raw(try ephemeral.sharedSecretFromKeyAgreement(with: pcStaticKey))
        let se = try identity.sharedSecret(with: pcEphemeralKey)
        let k = LinkCrypto.sessionKeys(ee: ee, es: es, se: se, macStatic: macStatic, macEphemeral: macEphemeral,
                                       pcStatic: pcStatic, pcEphemeral: pcEphemeral)
        session.cipher = FrameCipher(sendKey: k.macToPC, receiveKey: k.pcToMac)
        conn.enterSession()

        // The PC speaks first with its info; a frame that decrypts proves it holds the key.
        try handle(try await conn.receive(timeout: 8), in: session)
        try Task.checkCancellation()
        phase = .connected
        rememberAddress(of: pc, conn)
        sendSubscriptionIfNeeded()

        var lastPing = Date.distantPast
        while !Task.isCancelled {
            if Date().timeIntervalSince(lastPing) > 5 {
                lastPing = Date()
                sendEncrypted(["t": "ping", "ts": Date().timeIntervalSince1970])
            }
            // The PC sends at least once a second while subscribed and always answers pings.
            try handle(try await conn.receive(timeout: 15), in: session)
        }
        throw CancellationError()
    }

    private func rememberAddress(of pc: PairedPC, _ conn: FramedConnection) {
        guard let address = conn.remoteHostPort else { return }
        let (host, port) = address
        guard host != pc.lastHost || port != pc.lastPort else { return }
        var updated = pc
        updated.lastHost = host
        updated.lastPort = port
        if let name = info?.host, !name.isEmpty { updated.name = name }
        try? keys.savePC(updated)
        if let i = pcs.firstIndex(where: { $0.publicKey == pc.publicKey }) { pcs[i] = updated }
        if activePC?.publicKey == pc.publicKey { activePC = updated }
    }

    // MARK: Incoming

    private func handle(_ sealed: Data, in session: ActiveLink) throws {
        guard link === session, var c = session.cipher else { throw CancellationError() }
        let frame = try c.open(sealed)
        session.cipher = c
        let now = Date()
        countBytes(sealed.count + 4, now: now)
        switch try Wire.type(of: frame) {
        case "info":
            let i = try Wire.decode(PCInfo.self, frame)
            if i != info { info = i }
        case "stats":
            let s = try Wire.decode(PCStats.self, frame)
            history.append(s, info: info, seconds: Double(wanted.every), at: now)
            stats = s
        case "procs":
            let list = try Wire.decode(ProcessList.self, frame).list
            history.append(list)
            if list != processes { processes = list }
        case "game":
            let g = try Wire.decode(PCGame.self, frame)
            history.append(g)
            if g != game { game = g }
        case "claude":
            setClaude(try Wire.decode(PCClaudeUsage.self, frame))
        case "pong":
            if let ts = try? JSONSerialization.jsonObject(with: frame) as? [String: Any],
               let sent = ts["ts"] as? Double {
                latency = max(0, now.timeIntervalSince1970 - sent) * 1000
            }
        default:
            break   // newer PC versions may send more; ignore what we don't know
        }
    }

    private func setClaude(_ usage: PCClaudeUsage?) {
        guard usage != claude else { return }
        claude = usage
        onClaudeUsage?(usage)
    }

    private func countBytes(_ n: Int, now: Date) {
        bytesSince += n
        let span = now.timeIntervalSince(bytesWindowStart)
        guard span >= 3 else { return }
        bandwidth = Double(bytesSince) / span
        bytesSince = 0
        bytesWindowStart = now
    }

    // MARK: Outgoing

    private func sendSubscriptionIfNeeded() {
        guard phase == .connected else { return }
        let w = wanted
        guard w != sentSubscription else { return }
        sentSubscription = w
        if !w.claude { setClaude(nil) }
        if !w.game { game = nil }
        if let data = try? Wire.encode(w) { sendEncrypted(data) }
    }

    private func sendEncrypted(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        sendEncrypted(data)
    }

    /// Seals and queues in one synchronous step, so frames leave in counter order.
    private func sendEncrypted(_ plaintext: Data) {
        guard let session = link, var c = session.cipher, let sealed = try? c.seal(plaintext) else { return }
        session.cipher = c
        let conn = session.connection
        Task { try? await conn.send(sealed) }
    }

    // MARK: Pairing

    /// Pairs with a PC found on the network (or typed in). The PC must have its
    /// "Pair a Mac" window open.
    public func pair(endpoint: NWEndpoint, displayName: String) {
        cancelPairing()
        let attempt = pairAttempt
        pairTask = Task { await self.runPairing(endpoint: endpoint, displayName: displayName, attempt: attempt) }
    }

    public func cancelPairing() {
        pairAttempt += 1   // whatever the running attempt still does is ignored from here on
        pairTask?.cancel()
        pairTask = nil
        if let conn = pairConnection {
            pairConnection = nil
            Task {
                try? await conn.send(Wire.encode(Bare(t: "pair-cancel", code: "cancelled")))
                conn.close()
            }
        }
        pairing = .none
    }

    public func dismissPairingResult() {
        if case .done = pairing { pairing = .none }
        if case .failed = pairing { pairing = .none }
    }

    /// The Mac's half of pairing (docs/PC_LINK.md). Nothing is trusted or stored until the PC
    /// has proven that the person typed this Mac's code into it.
    private func runPairing(endpoint: NWEndpoint, displayName: String, attempt: Int) async {
        func current() -> Bool { attempt == pairAttempt }
        pairing = .connecting(displayName)
        let conn = FramedConnection(endpoint: endpoint)
        pairConnection = conn
        defer {
            conn.close()
            if pairConnection === conn { pairConnection = nil }
        }
        do {
            try await conn.open()
            let identity = try keys.identity()
            let macKey = identity.publicKeyData
            try await conn.send(Wire.encode(PairHello(id: macKey.base64EncodedString(), name: Self.macName)))

            // The PC commits to its nonce before it sees ours, so neither side can steer the code.
            let first = try await conn.receive(timeout: 10)
            guard try Wire.type(of: first) == "pair-commit" else { throw Self.refusal(first, pcName: displayName) }
            let commit = try Wire.decode(PairCommit.self, first)
            let pcKey = try Wire.base64(commit.id, expect: 65)
            _ = try P256.KeyAgreement.PublicKey(x963Representation: pcKey)   // must be a real point on the curve
            let commitment = try Wire.base64(commit.c, expect: 32)
            let pcName = Self.cleanName(commit.name, fallback: displayName)

            let macNonce = LinkCrypto.random(16)
            try await conn.send(Wire.encode(PairNonce(n: macNonce.base64EncodedString())))
            let second = try await conn.receive(timeout: 10)
            guard try Wire.type(of: second) == "pair-nonce" else { throw Self.refusal(second, pcName: pcName) }
            let pcNonce = try Wire.base64(try Wire.decode(PairNonce.self, second).n, expect: 16)
            guard LinkCrypto.equal(LinkCrypto.commitment(nonce: pcNonce, pcKey: pcKey, macKey: macKey), commitment) else {
                throw LinkError.protocolError("The PC's pairing answer didn't check out, so pairing stopped. Try again.")
            }

            // The code: 6 digits both sides computed (they only agree when nobody sits in
            // between) and 6 secret digits that never touch the network.
            let transcript = LinkCrypto.pairingTranscript(macKey: macKey, pcKey: pcKey, macNonce: macNonce, pcNonce: pcNonce)
            let secret = LinkCrypto.pairingSecret()
            guard current() else { return }
            pairing = .showCode(code: LinkCrypto.pairingCheck(transcript) + secret, pcName: pcName)

            // The PC proves the person typed our code there.
            let third = try await conn.receive(timeout: 150)
            guard try Wire.type(of: third) == "pair-confirm" else { throw Self.refusal(third, pcName: pcName) }
            let proof = try Wire.base64(try Wire.decode(PairConfirm.self, third).m, expect: 32)
            guard LinkCrypto.equal(proof, LinkCrypto.pairingConfirm(transcript: transcript, side: .pc, secret: secret)) else {
                try? await conn.send(Wire.encode(Bare(t: "pair-cancel", code: "wrong-code")))
                throw LinkError.rejected("The code typed on \(pcName) didn't match, so pairing stopped. Try again.")
            }
            guard current() else { return }

            // Trust the PC, then prove ourselves so that it trusts this Mac.
            let address = conn.remoteHostPort
            let pc = PairedPC(publicKey: pcKey, name: pcName, lastHost: address?.0, lastPort: address?.1, pairedAt: Date())
            try keys.savePC(pc)
            do {
                let mine = LinkCrypto.pairingConfirm(transcript: transcript, side: .mac, secret: secret)
                try await conn.send(Wire.encode(PairConfirm(m: mine.base64EncodedString())))
            } catch {
                try? keys.forgetPC(pc.fingerprint)
                throw error
            }
            UserDefaults.standard.set(pc.fingerprint, forKey: "link.activePC")
            loadedPCs = true
            reloadPCs()
            clearState()
            pairing = .done(pcName)
            restart()
        } catch {
            guard current() else { return }   // cancelled here; the screen has already moved on
            pairing = .failed((error as? LinkError)?.description ?? error.localizedDescription)
        }
    }

    /// Why the PC stopped pairing. Only the fixed codes are believed: free text from a peer
    /// that hasn't been authenticated is never shown.
    private static func refusal(_ frame: Data, pcName: String) -> LinkError {
        guard let bare = try? Wire.decode(Bare.self, frame), bare.t == "error" || bare.t == "pair-cancel" else {
            return .badFrame
        }
        switch bare.code {
        case "not-pairing":
            return .rejected("\(pcName) isn't accepting new Macs right now. Open Halcyon Link on the PC, choose “Pair a Mac”, then try again.")
        case "busy":
            return .rejected("\(pcName) is in the middle of pairing with another device. Try again in a moment.")
        case "version":
            return .rejected("\(pcName) runs a different version of Halcyon Link. Update both apps.")
        case "wrong-code":
            return .rejected("The code typed on \(pcName) didn't match, so pairing stopped. Try again.")
        case "timeout":
            return .rejected("The code wasn't typed on \(pcName) in time. Try again.")
        case "cancelled":
            return .rejected("Pairing was cancelled on \(pcName).")
        default:
            return .rejected("\(pcName) stopped pairing. Try again.")
        }
    }

    /// A peer-supplied name made safe to show: one line, no control characters, 64 at most.
    nonisolated static func cleanName(_ raw: String, fallback: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) { continue }
            scalars.append(scalar)
            if scalars.count >= 64 { break }
        }
        let name = String(scalars).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? fallback : name
    }

    private func clearState() {
        info = nil
        stats = nil
        processes = []
        game = nil
        latency = nil
        bandwidth = nil
        bytesSince = 0
        bytesWindowStart = Date()
        setClaude(nil)
        history = PCHistory()
    }

    static var macName: String {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
    }
}

/// Graph histories for the PC window, the session and the widget (one sample per stats
/// message: five minutes at one a second), and what this session has added up so far.
public struct PCHistory: Equatable, Sendable {
    public static let capacity = 300

    public struct Pair: Equatable, Sendable {
        public var a = MetricHistory(capacity: PCHistory.capacity)
        public var b = MetricHistory(capacity: PCHistory.capacity)
        /// Bytes moved this session, each way.
        public var totalA: Double = 0
        public var totalB: Double = 0
    }

    public struct Disk: Equatable, Sendable {
        public var io = Pair()
        public var active = MetricHistory(capacity: PCHistory.capacity)
    }

    public struct Range: Equatable, Sendable {
        public var low: Double
        public var high: Double
    }

    public struct Process: Equatable, Sendable {
        public var cpu = MetricHistory(capacity: 150)
        public var mem = MetricHistory(capacity: 150)
        public var gpu = MetricHistory(capacity: 150)
    }

    public var cpu = MetricHistory(capacity: capacity)
    public var gpu = MetricHistory(capacity: capacity)
    public var memory = MetricHistory(capacity: capacity)
    public var vram = MetricHistory(capacity: capacity)
    public var netRx = MetricHistory(capacity: capacity)
    public var netTx = MetricHistory(capacity: capacity)
    public var cpuTemp = MetricHistory(capacity: capacity)
    public var gpuTemp = MetricHistory(capacity: capacity)
    public var power = MetricHistory(capacity: capacity)
    public var cpuPower = MetricHistory(capacity: capacity)
    public var gpuPower = MetricHistory(capacity: capacity)
    /// Each part of the power breakdown, by kind (cpu, gpu, mem, disk, fan, board, psu, rest).
    public var powerParts: [String: MetricHistory] = [:]
    public var cpuClock = MetricHistory(capacity: capacity)
    public var gpuClock = MetricHistory(capacity: capacity)
    public var diskRead = MetricHistory(capacity: capacity)
    public var diskWrite = MetricHistory(capacity: capacity)
    /// Each logical processor, in the PC's order.
    public var cores: [MetricHistory] = []
    /// Each physical disk, by its number.
    public var disks: [Int: Disk] = [:]
    /// Each network adapter, by name.
    public var nets: [String: Pair] = [:]
    /// Each temperature and fan, by name, with the lowest and highest seen this session.
    public var temps: [String: MetricHistory] = [:]
    public var fans: [String: MetricHistory] = [:]
    public var ranges: [String: Range] = [:]
    /// The game: frames per second, the longest frame of each second, the 1% low.
    public var fps = MetricHistory(capacity: capacity)
    public var frameMax = MetricHistory(capacity: capacity)
    public var low1 = MetricHistory(capacity: capacity)
    public var gameName: String?
    /// Each program in the process list, by name.
    public var processes: [String: Process] = [:]

    /// This session: bytes received and sent by the PC, read and written by its disks, and
    /// the energy it used (watt-hours).
    public var received: Double = 0
    public var sent: Double = 0
    public var read: Double = 0
    public var written: Double = 0
    public var energy: Double = 0
    public var since: Date?
    private var lastAt: Date?

    /// Average, highest and lowest of a reading over the whole session (the graphs only keep
    /// the last few minutes).
    public struct Running: Equatable, Sendable {
        public private(set) var count = 0
        public private(set) var sum = 0.0
        public private(set) var peak = -Double.infinity
        public private(set) var low = Double.infinity
        public var average: Double? { count > 0 ? sum / Double(count) : nil }
        public var highest: Double? { count > 0 ? peak : nil }
        public var lowest: Double? { count > 0 ? low : nil }
        /// How many samples were at or above a level.
        public private(set) var above: [Double: Int] = [:]

        mutating func add(_ v: Double, levels: [Double] = []) {
            guard v.isFinite else { return }
            count += 1
            sum += v
            peak = max(peak, v)
            low = min(low, v)
            for l in levels where v >= l { above[l, default: 0] += 1 }
        }

        /// Share of the session at or above a level, 0...1.
        public func share(above level: Double) -> Double? {
            count > 0 ? Double(above[level] ?? 0) / Double(count) : nil
        }
    }

    /// Session-long figures, by name: cpu, gpu, memory, vram, cpuTemp, gpuTemp, power,
    /// cpuPower, gpuPower, netRx, netTx, and disk.N.read / .write / .active.
    public var session: [String: Running] = [:]

    mutating func track(_ name: String, _ v: Double?, levels: [Double] = []) {
        guard let v else { return }
        session[name, default: Running()].add(v, levels: levels)
    }

    public init() {}

    mutating func append(_ s: PCStats, info: PCInfo?, seconds: Double = 1, at now: Date = Date()) {
        // Totals add up the rate over the time since the last message (a gap counts as one interval).
        var dt = seconds
        if let lastAt { dt = min(max(now.timeIntervalSince(lastAt), 0), seconds * 3 + 1) }
        lastAt = now
        if since == nil { since = now }

        if let v = s.cpu { cpu.append(v) }
        if let v = s.gpu { gpu.append(v) }
        track("cpu", s.cpu, levels: [0.8])
        track("gpu", s.gpu, levels: [0.8])
        track("cpuTemp", s.cpuTemp ?? s.sysTemp)
        track("gpuTemp", s.gpuTemp)
        track("power", s.totalPower)
        track("cpuPower", s.cpuPower)
        track("gpuPower", s.gpuPower)
        track("cpuMHz", s.cpuMHz)
        track("gpuMHz", s.gpuMHz)
        track("netRx", s.netRx)
        track("netTx", s.netTx)
        if let used = s.ramUsed, let total = s.ramTotal ?? info?.ram, total > 0 { track("memory", Double(used) / Double(total)) }
        if let used = s.vramUsed { track("vram", Double(used)) }
        if let c = s.commit, let l = s.commitLimit, l > 0 { track("commit", Double(c) / Double(l)) }
        for d in s.disks ?? [] {
            track("disk.\(d.i).read", d.r)
            track("disk.\(d.i).write", d.w)
            track("disk.\(d.i).active", d.a, levels: [0.9])
        }
        if let used = s.ramUsed, let total = s.ramTotal ?? info?.ram, total > 0 {
            memory.append(Double(used) / Double(total))
        }
        if let used = s.vramUsed, let total = s.vramTotal ?? info?.vram, total > 0 {
            vram.append(Double(used) / Double(total))
        }
        netRx.append(s.netRx ?? 0)
        netTx.append(s.netTx ?? 0)
        received += (s.netRx ?? 0) * dt
        sent += (s.netTx ?? 0) * dt
        if let t = s.cpuTemp ?? s.sysTemp { cpuTemp.append(t) }
        if let t = s.gpuTemp { gpuTemp.append(t) }
        if let w = s.totalPower {
            power.append(w)
            energy += w * dt / 3600
        }
        if let w = s.cpuPower { cpuPower.append(w) }
        if let w = s.gpuPower { gpuPower.append(w) }
        for part in s.power?.parts ?? [] {
            powerParts[part.k, default: MetricHistory(capacity: Self.capacity)].append(part.w)
        }
        if powerParts.count > 12 {
            powerParts = powerParts.filter { k, _ in s.power?.parts.contains { $0.k == k } == true }
        }
        if let m = s.cpuMHz { cpuClock.append(m) }
        if let m = s.gpuMHz { gpuClock.append(m) }
        if let r = s.diskRead {
            diskRead.append(r)
            read += r * dt
        }
        if let w = s.diskWrite {
            diskWrite.append(w)
            written += w * dt
        }
        if let loads = s.cores {
            if cores.count != loads.count { cores = loads.map { _ in MetricHistory(capacity: Self.capacity) } }
            for (i, v) in loads.enumerated() { cores[i].append(v) }
        }
        for d in s.disks ?? [] {
            var h = disks[d.i] ?? Disk()
            h.io.a.append(d.r)
            h.io.b.append(d.w)
            h.io.totalA += d.r * dt
            h.io.totalB += d.w * dt
            h.active.append(d.a)
            disks[d.i] = h
        }
        for n in s.nets ?? [] {
            var h = nets[n.name] ?? Pair()
            h.a.append(n.rx)
            h.b.append(n.tx)
            h.totalA += n.rx * dt
            h.totalB += n.tx * dt
            nets[n.name] = h
        }
        if nets.count > 16 { nets = nets.filter { name, _ in s.nets?.contains { $0.name == name } == true } }
        func sensors(_ list: [PCSensor]?, into map: inout [String: MetricHistory]) {
            for x in list ?? [] {
                map[x.n, default: MetricHistory(capacity: Self.capacity)].append(x.v)
                if var r = ranges[x.n] {
                    r.low = min(r.low, x.v)
                    r.high = max(r.high, x.v)
                    ranges[x.n] = r
                } else {
                    ranges[x.n] = Range(low: x.v, high: x.v)
                }
            }
            if map.count > 64 { map = map.filter { name, _ in list?.contains { $0.n == name } == true } }
        }
        sensors(s.temps, into: &temps)
        sensors(s.fans, into: &fans)
    }

    mutating func append(_ g: PCGame) {
        guard g.isPlaying, let fps = g.fps else { return }
        if g.name != gameName {
            // Another game: its graphs start empty.
            gameName = g.name
            self.fps = MetricHistory(capacity: Self.capacity)
            frameMax = MetricHistory(capacity: Self.capacity)
            low1 = MetricHistory(capacity: Self.capacity)
        }
        self.fps.append(fps)
        frameMax.append(g.ftMax ?? 0)
        low1.append(g.low1 ?? 0)
    }

    mutating func append(_ list: [PCProcess]) {
        var next: [String: Process] = [:]
        for p in list {
            var h = processes[p.name] ?? Process()
            h.cpu.append(p.cpu)
            h.mem.append(Double(p.mem))
            h.gpu.append(p.gpu ?? 0)
            next[p.name] = h
        }
        processes = next
    }
}

// MARK: - Demo

extension LinkSession {
    /// Shows a made-up PC instead of connecting: for CI screenshots, and to look around the
    /// session before a PC is paired. Nothing goes on the network.
    public func startDemo() {
        guard !isDemo else { return }
        stopLoop()
        isDemo = true
        loadedPCs = true
        let pc = PairedPC(publicKey: Data([4] + Array(repeating: 7, count: 64)), name: "DESKTOP-HALCYON",
                          lastHost: nil, lastPort: nil, pairedAt: Date())
        pcs = [pc]
        activePC = pc
        phase = .connected
        var i = PCInfo(host: "DESKTOP-HALCYON", os: "Windows 11 Pro 24H2", cpu: "AMD Ryzen 7 7800X3D 8-Core Processor",
                       cores: 16, gpu: "NVIDIA GeForce RTX 4080 SUPER", ram: 32 << 30, vram: 16 << 30)
        i.cpuBaseMHz = 4_200
        i.physicalCores = 8
        i.sockets = 1
        i.l1 = 512 << 10
        i.l2 = 8 << 20
        i.l3 = 96 << 20
        i.virtualization = true
        i.ramSpeed = 6_000
        i.ramType = "DDR5"
        i.ramForm = "DIMM"
        i.ramSlots = 4
        i.ramSlotsUsed = 2
        i.disks = [PCDiskInfo(i: 0, model: "Samsung SSD 990 PRO 2TB", bus: "NVMe", ssd: true, size: 2_000_398_934_016),
                   PCDiskInfo(i: 1, model: "WDC WD20EZBX-00AYRA0", bus: "SATA", ssd: false, size: 2_000_398_934_016)]
        info = i
        latency = 3
        let hour = Int(Date().timeIntervalSince1970 / 3600)
        func bucket(day: Int? = nil, hour: Int? = nil, _ output: Int) -> PCClaudeUsage.Bucket {
            PCClaudeUsage.Bucket(d: day, h: hour, m: "claude-opus-5-5", i: output / 20, o: output,
                                 w5: output * 4, w1: nil, r: output * 60, n: output / 900)
        }
        setClaude(PCClaudeUsage(
            shared: true, has: true, hook: true,
            days: (0..<7).map { bucket(day: Self.dayNumber(Date().addingTimeInterval(-Double($0) * 86400)), [52_000, 31_000, 88_000, 12_000, 0, 64_000, 40_000][$0]) }
                .filter { ($0.o ?? 0) > 0 },
            hours: [bucket(hour: hour, 18_000), bucket(hour: hour - 1, 22_000)],
            sessions: [PCClaudeUsage.Session(id: "demo-1", p: "robotics", m: "claude-opus-5-5",
                                             s: Date().timeIntervalSince1970 - 3600, l: Date().timeIntervalSince1970 - 40,
                                             w: false, i: 2_000, o: 40_000, w5: 160_000, w1: nil, r: 2_400_000, n: 44)],
            limits: .init(five: .init(p: 38, r: Date().timeIntervalSince1970 + 2.2 * 3600),
                          week: .init(p: 61, r: Date().timeIntervalSince1970 + 3.5 * 86400),
                          at: Date().timeIntervalSince1970)))
        demoStarted = Date().timeIntervalSince1970 - 47 * 60
        let start = Date().addingTimeInterval(-120)
        for k in 0..<120 { demoStep(at: start.addingTimeInterval(Double(k))) }
        demoTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { LinkSession.shared.demoStep(at: Date()) }
        }
    }

    public nonisolated static func dayNumber(_ date: Date) -> Int {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return (c.year ?? 0) * 10000 + (c.month ?? 0) * 100 + (c.day ?? 0)
    }

    private func demoStep(at now: Date) {
        demoTick += 1
        let t = Double(demoTick)
        func wave(_ period: Double, _ phase: Double = 0) -> Double { (sin(t / period + phase) + 1) / 2 }
        var s = PCStats()
        let load = 0.28 + 0.38 * wave(9) + 0.08 * wave(2.3, 1)
        s.cores = (0..<16).map { i in min(1, max(0.02, load + 0.25 * sin(t / 3 + Double(i)) + 0.1 * sin(t / 1.3 + Double(i * i)))) }
        s.cpu = (s.cores ?? []).reduce(0, +) / 16
        s.cpuMHz = 4_200 + 700 * wave(5)
        s.cpuTemp = 58 + 18 * load
        s.cpuPower = 38 + 70 * load
        s.gpu = 0.55 + 0.35 * wave(7, 2)
        s.gpuTemp = 61 + 12 * (s.gpu ?? 0)
        s.gpuMHz = 2_550
        s.gpuMemMHz = 11_200
        s.gpuMemBusy = 0.3 + 0.3 * (s.gpu ?? 0)
        s.gpuEnc = 0.12
        s.gpuDec = 0
        s.gpuPower = 140 + 160 * (s.gpu ?? 0)
        s.gpuPowerLimit = 320
        s.gpuFan = 0.42 + 0.2 * (s.gpu ?? 0)
        s.vramUsed = UInt64((9.4 + 0.6 * wave(11)) * 1_073_741_824)
        s.vramTotal = 16 << 30
        s.ramTotal = 32 << 30
        s.ramUsed = UInt64((14.2 + 1.5 * wave(20)) * 1_073_741_824)
        s.commit = UInt64((19.8 + 1.5 * wave(20)) * 1_073_741_824)
        s.commitLimit = 37 << 30
        s.cached = UInt64(9.1 * 1_073_741_824)
        s.pagedPool = 612 << 20
        s.nonpagedPool = 388 << 20
        s.processes = 284
        s.threads = 4_112
        s.handles = 131_870
        s.netRx = 2_400_000 * wave(4, 3) + 40_000
        s.netTx = 300_000 * wave(6) + 12_000
        s.nets = [PCNetIO(name: "Ethernet", kind: "e", rx: s.netRx ?? 0, tx: s.netTx ?? 0, speed: 2_500_000_000,
                          ip: "192.168.1.42")]
        let r0 = 18_000_000 * pow(wave(5, 1), 4), w0 = 6_000_000 * pow(wave(8, 2), 3)
        s.diskRead = r0 + 400_000
        s.diskWrite = w0 + 90_000
        s.disks = [PCDiskIO(i: 0, letters: "C:", r: r0, w: w0, a: min(1, 0.03 + r0 / 60_000_000 + w0 / 30_000_000), temp: 41),
                   PCDiskIO(i: 1, letters: "D:", r: 400_000, w: 90_000, a: 0.02, temp: 33)]
        s.uptime = 3 * 86_400 + 4 * 3_600 + t
        s.sysTemp = 41
        s.onAC = true
        s.drives = [PCDrive(name: "C:", used: 1_212 << 30, total: 1_862 << 30),
                    PCDrive(name: "D:", used: 1_430 << 30, total: 1_862 << 30)]
        let ccd = (s.cpuTemp ?? 60) - 4
        s.temps = [PCSensor(n: "CPU (Tctl/Tdie)", k: "c", v: s.cpuTemp ?? 60),
                   PCSensor(n: "CPU CCD1 (Tdie)", k: "c", v: ccd),
                   PCSensor(n: "GPU Temperature", k: "g", v: s.gpuTemp ?? 60),
                   PCSensor(n: "GPU Hot Spot Temperature", k: "g", v: (s.gpuTemp ?? 60) + 11),
                   PCSensor(n: "GPU Memory Junction Temperature", k: "g", v: (s.gpuTemp ?? 60) + 6),
                   PCSensor(n: "Motherboard", k: "b", v: 36 + 2 * wave(30)),
                   PCSensor(n: "Chipset", k: "b", v: 49 + 2 * wave(25)),
                   PCSensor(n: "Samsung SSD 990 PRO Drive Temperature", k: "d", v: 41 + 3 * wave(40)),
                   PCSensor(n: "WDC WD20EZBX Drive Temperature", k: "d", v: 33)]
        s.fans = [PCSensor(n: "CPU fan", k: "o", v: (900 + 600 * load).rounded()),
                  PCSensor(n: "Pump", k: "o", v: 2_400),
                  PCSensor(n: "Front fans", k: "o", v: (720 + 300 * load).rounded()),
                  PCSensor(n: "GPU fan 1", k: "g", v: (1_200 + 700 * (s.gpu ?? 0)).rounded())]
        let cpuW = s.cpuPower ?? 60, gpuW = s.gpuPower ?? 200
        let fansW = 0.6 + 2.2 * load
        let dc = cpuW + gpuW + 5 + 1.2 + 3 * pow(wave(5, 1), 4) + fansW + 20
        s.power = PCPower(total: dc / 0.9, est: true, src: "parts", parts: [
            .init(n: "CPU", k: "cpu", w: cpuW), .init(n: "GPU", k: "gpu", w: gpuW),
            .init(n: "Memory", k: "mem", w: 5, e: true),
            .init(n: "Drives", k: "disk", w: 1.2 + 3 * pow(wave(5, 1), 4), e: true),
            .init(n: "Fans", k: "fan", w: fansW, e: true),
            .init(n: "Motherboard, chipset and USB", k: "board", w: 20, e: true),
            .init(n: "Power supply loss", k: "psu", w: dc / 0.9 - dc, e: true),
        ])
        s.energy = PCEnergy(wh: 412.6 + Double(demoTick) * (dc / 0.9) / 3600, peak: 486,
                            since: demoStarted - 3 * 3600 - 1_260, from: "boot", est: true)
        history.append(s, info: info, seconds: 1, at: now)
        stats = s
        bandwidth = 1_480 + 120 * wave(3)
        if demoTick % 2 == 0 || processes.isEmpty {
            let names = ["javaw.exe", "chrome.exe", "Discord.exe", "Spotify.exe", "explorer.exe", "dwm.exe",
                         "Code.exe", "steamwebhelper.exe", "HalcyonLink.exe", "MsMpEng.exe"]
            processes = names.enumerated().map { i, name in
                PCProcess(pid: 1000 + i * 412, name: name,
                          cpu: max(0.001, (0.22 / Double(i + 1)) * (0.6 + 0.8 * wave(3, Double(i)))),
                          mem: UInt64((1_800 - i * 160) << 20), gpu: i == 0 ? 0.62 : (i == 1 ? 0.04 : nil))
            }
            history.append(processes)
        }
        // A game in front: frame rate around 144, with a dip now and then.
        var g = PCGame(state: "playing")
        g.name = "Minecraft"
        g.exe = "javaw.exe"
        g.pid = 1000
        g.api = "Other"
        let dip = demoTick % 37 < 2 ? 0.55 : 1.0
        g.fps = ((138 + 9 * sin(t / 4) + 4 * sin(t / 1.7)) * dip).rounded()
        g.avg = 141.2
        g.low1 = 96.4 + 3 * wave(13)
        g.low01 = 71.8
        g.ft = 1000 / (g.fps ?? 140)
        g.ftMax = (g.ft ?? 7) * (dip < 1 ? 3.2 : 1.6 + 0.3 * wave(2.1))
        g.stutters = 3
        g.frames = UInt64(47 * 60 * 141) + UInt64(demoTick * 141)
        g.since = demoStarted
        history.append(g)
        game = g
    }
}
