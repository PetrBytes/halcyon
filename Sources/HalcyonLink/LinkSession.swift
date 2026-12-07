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
/// samples what is subscribed, and audio meters run only while a mixer is visible.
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
    public private(set) var audio: PCAudio?
    public private(set) var levels: PCLevels?
    public private(set) var latency: Double?
    public private(set) var history = PCHistory()

    @ObservationIgnored private var counts = [0, 0, 0, 0]   // stats, procs, audio, levels
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var pairTask: Task<Void, Never>?
    @ObservationIgnored private var idleDisconnect: DispatchWorkItem?
    @ObservationIgnored private var link: ActiveLink?
    @ObservationIgnored private var runGeneration = 0
    @ObservationIgnored private var sentSubscription: Subscription?
    @ObservationIgnored private var pairConnection: FramedConnection?
    @ObservationIgnored private var pairAttempt = 0
    @ObservationIgnored private var pendingSets: [String: SetCommand] = [:]
    @ObservationIgnored private var flushScheduled = false
    @ObservationIgnored private var localEdits: [String: Date] = [:]
    @ObservationIgnored private var settleScheduled = false
    /// The mixer exactly as the PC last reported it. Windows is the source of truth: `audio`
    /// only differs from this for a moment, while a slider is being dragged here.
    @ObservationIgnored private var pcAudio: PCAudio?
    /// App icons arrive once per session and connection; later updates leave them out.
    @ObservationIgnored private var sessionIcons: [String: String] = [:]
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
        Subscription(stats: counts[0] > 0, procs: counts[1] > 0, audio: counts[2] > 0, levels: counts[3] > 0)
    }

    private func adjust(_ s: Subscription, by delta: Int) {
        if s.stats { counts[0] += delta }
        if s.procs { counts[1] += delta }
        if s.audio { counts[2] += delta }
        if s.levels { counts[3] += delta }
        loadPCsIfNeeded()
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
        forgetMixerState()
    }

    // MARK: Connection loop

    private func ensureRunning() {
        guard runTask == nil else { return }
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
                // Without a link the PC's mixer carries on by itself, and whatever it has
                // when the link returns is what counts. Never show or resend stale values.
                forgetMixerState()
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
        switch try Wire.type(of: frame) {
        case "info":
            let i = try Wire.decode(PCInfo.self, frame)
            if i != info { info = i }
        case "stats":
            let s = try Wire.decode(PCStats.self, frame)
            stats = s
            history.append(s, info: info)
        case "procs":
            let list = try Wire.decode(ProcessList.self, frame).list
            if list != processes { processes = list }
        case "audio":
            var a = try Wire.decode(PCAudio.self, frame)
            for i in a.sessions.indices {
                if let icon = a.sessions[i].icon {
                    sessionIcons[a.sessions[i].id] = icon
                } else {
                    a.sessions[i].icon = sessionIcons[a.sessions[i].id]
                }
            }
            if sessionIcons.count > 128 {
                let live = Set(a.sessions.map(\.id))
                sessionIcons = sessionIcons.filter { live.contains($0.key) }
            }
            pcAudio = a
            keepLocalEdits(&a, now: now)
            if a != audio { audio = a }
        case "levels":
            levels = try Wire.decode(PCLevels.self, frame)
        case "pong":
            if let ts = try? JSONSerialization.jsonObject(with: frame) as? [String: Any],
               let sent = ts["ts"] as? Double {
                latency = max(0, now.timeIntervalSince1970 - sent) * 1000
            }
        default:
            break   // newer PC versions may send more; ignore what we don't know
        }
    }

    /// While the person drags a slider, the PC's echo of an older value mustn't yank it back.
    private func keepLocalEdits(_ a: inout PCAudio, now: Date) {
        localEdits = localEdits.filter { now.timeIntervalSince($0.value) < 0.8 }
        guard !localEdits.isEmpty, let old = audio else { return }
        for i in a.sessions.indices where localEdits["session:" + a.sessions[i].id] != nil {
            if let mine = old.sessions.first(where: { $0.id == a.sessions[i].id }) {
                a.sessions[i].volume = mine.volume
                a.sessions[i].muted = mine.muted
            }
        }
        for i in a.devices.indices where localEdits["device:" + a.devices[i].id] != nil {
            if let mine = old.devices.first(where: { $0.id == a.devices[i].id }) {
                a.devices[i].volume = mine.volume
                a.devices[i].muted = mine.muted
            }
        }
        if var sonar = a.sonar, let oldSonar = old.sonar {
            for i in sonar.channels.indices where localEdits["sonar:" + sonar.channels[i].id] != nil {
                if let mine = oldSonar.channels.first(where: { $0.id == sonar.channels[i].id }) {
                    sonar.channels[i].volume = mine.volume
                    sonar.channels[i].muted = mine.muted
                }
            }
            if localEdits["chatmix:"] != nil { sonar.chatMix = oldSonar.chatMix }
            a.sonar = sonar
        }
    }

    /// Once a drag here has ended, show what the PC really has. Its report may have arrived
    /// while the slider was still held, and Windows wins any disagreement.
    private func settleMixer() {
        settleScheduled = false
        let now = Date()
        localEdits = localEdits.filter { now.timeIntervalSince($0.value) < 0.8 }
        if !localEdits.isEmpty { scheduleSettle() }
        guard var a = pcAudio else { return }
        keepLocalEdits(&a, now: now)
        if a != audio { audio = a }
    }

    private func scheduleSettle() {
        guard !settleScheduled else { return }
        settleScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
            MainActor.assumeIsolated { LinkSession.shared.settleMixer() }
        }
    }

    private func forgetMixerState() {
        audio = nil
        levels = nil
        pcAudio = nil
        sessionIcons.removeAll()
        pendingSets.removeAll()
        localEdits.removeAll()
    }

    // MARK: Outgoing

    private func sendSubscriptionIfNeeded() {
        guard phase == .connected else { return }
        let w = wanted
        guard w != sentSubscription else { return }
        sentSubscription = w
        if !w.levels { levels = nil }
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

    // MARK: Remote mixer commands

    public func setSessionVolume(_ id: String, _ volume: Double) {
        mutateAudio { a in if let i = a.sessions.firstIndex(where: { $0.id == id }) { a.sessions[i].volume = volume } }
        queue(SetCommand(target: "session", id: id, volume: volume), key: "session:" + id)
    }

    public func toggleSessionMute(_ id: String) {
        guard let s = audio?.sessions.first(where: { $0.id == id }) else { return }
        mutateAudio { a in if let i = a.sessions.firstIndex(where: { $0.id == id }) { a.sessions[i].muted.toggle() } }
        queue(SetCommand(target: "session", id: id, muted: !s.muted), key: "session-mute:" + id, editKey: "session:" + id)
    }

    public func setDeviceVolume(_ id: String, _ volume: Double) {
        mutateAudio { a in if let i = a.devices.firstIndex(where: { $0.id == id }) { a.devices[i].volume = volume } }
        queue(SetCommand(target: "device", id: id, volume: volume), key: "device:" + id)
    }

    public func toggleDeviceMute(_ id: String) {
        guard let d = audio?.devices.first(where: { $0.id == id }) else { return }
        mutateAudio { a in if let i = a.devices.firstIndex(where: { $0.id == id }) { a.devices[i].muted.toggle() } }
        queue(SetCommand(target: "device", id: id, muted: !d.muted), key: "device-mute:" + id, editKey: "device:" + id)
    }

    public func makeDefaultDevice(_ id: String) {
        mutateAudio { a in for i in a.devices.indices { a.devices[i].isDefault = a.devices[i].id == id } }
        queue(SetCommand(target: "device", id: id, makeDefault: true), key: "device-default:" + id)
    }

    public func setSonarVolume(_ channel: String, _ volume: Double) {
        mutateAudio { a in
            if let i = a.sonar?.channels.firstIndex(where: { $0.id == channel }) { a.sonar?.channels[i].volume = volume }
        }
        queue(SetCommand(target: "sonar", id: channel, volume: volume), key: "sonar:" + channel)
    }

    public func toggleSonarMute(_ channel: String) {
        guard let c = audio?.sonar?.channels.first(where: { $0.id == channel }) else { return }
        mutateAudio { a in
            if let i = a.sonar?.channels.firstIndex(where: { $0.id == channel }) { a.sonar?.channels[i].muted.toggle() }
        }
        queue(SetCommand(target: "sonar", id: channel, muted: !c.muted), key: "sonar-mute:" + channel, editKey: "sonar:" + channel)
    }

    public func setChatMix(_ value: Double) {
        mutateAudio { a in a.sonar?.chatMix = value }
        queue(SetCommand(target: "chatmix", value: min(max(value, -1), 1)), key: "chatmix:")
    }

    private func mutateAudio(_ change: (inout PCAudio) -> Void) {
        guard var a = audio else { return }
        change(&a)
        audio = a
    }

    /// Slider drags fire many changes; send at most ~25 a second per control, always the latest.
    private func queue(_ command: SetCommand, key: String, editKey: String? = nil) {
        guard link?.cipher != nil else { return }   // no link: the PC is on its own, nothing is queued
        localEdits[editKey ?? key] = Date()
        scheduleSettle()
        pendingSets[key] = command
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            MainActor.assumeIsolated { LinkSession.shared.flush() }
        }
    }

    private func flush() {
        flushScheduled = false
        let commands = pendingSets.values
        pendingSets.removeAll()
        for command in commands {
            if let data = try? Wire.encode(command) { sendEncrypted(data) }
        }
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
        forgetMixerState()
        latency = nil
        history = PCHistory()
    }

    static var macName: String {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
    }
}

/// Sparkline histories for the PC window and widget (one sample per stats message).
public struct PCHistory: Equatable, Sendable {
    public var cpu = MetricHistory(capacity: 90)
    public var gpu = MetricHistory(capacity: 90)
    public var memory = MetricHistory(capacity: 90)
    public var netRx = MetricHistory(capacity: 90)
    public var netTx = MetricHistory(capacity: 90)
    public var cpuTemp = MetricHistory(capacity: 90)
    public var gpuTemp = MetricHistory(capacity: 90)

    mutating func append(_ s: PCStats, info: PCInfo?) {
        if let v = s.cpu { cpu.append(v) }
        if let v = s.gpu { gpu.append(v) }
        if let used = s.ramUsed, let total = s.ramTotal ?? info?.ram, total > 0 {
            memory.append(Double(used) / Double(total))
        }
        netRx.append(s.netRx ?? 0)
        netTx.append(s.netTx ?? 0)
        if let t = s.cpuTemp { cpuTemp.append(t) }
        if let t = s.gpuTemp { gpuTemp.append(t) }
    }
}
