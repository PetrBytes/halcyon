import Darwin
import Foundation

/// Reads Claude Code transcripts incrementally and keeps running totals.
///
/// Transcripts are JSON Lines files under `~/.claude/projects/<folder>/<session>.jsonl`.
/// Assistant lines carry `message.usage`. One response can appear on several lines (one per
/// content block, and again when a session is resumed into a new file), so responses are
/// counted once per message id + request id; of consecutive lines for the same response the
/// one with the most output tokens wins.
///
/// Only the bytes appended since the last read are parsed, so keeping up with a busy session
/// costs next to nothing. Not thread-safe: use it from one serial queue.
final class ClaudeUsageLedger {
    struct Session {
        var id: String
        var directory: String?
        var branch: String?
        var model: String?
        var started: TimeInterval = 0
        var lastActivity: TimeInterval = 0
        var totals = UsageTotals()
        var awaitingUser = false
        var customTitle: String?
        var summary: String?
        var firstPrompt: String?
    }

    private struct FileState {
        var offset: UInt64 = 0
        /// Session id from the file name (lines carry their own, which wins).
        var sessionID: String
    }

    private struct Response {
        var key: Int?
        var model: String
        var tokens: TokenCounts
        var fast: Bool
        var time: TimeInterval
        var session: String
    }

    private var files: [String: FileState] = [:]
    private var seen = Set<Int>()
    /// Local day (YYYYMMDD) → model id → totals.
    private(set) var days: [Int: [String: UsageTotals]] = [:]
    /// Hours since 1970 → totals (last 8 days).
    private(set) var hours: [Int: UsageTotals] = [:]
    private(set) var sessions: [String: Session] = [:]
    private var pending: Response?
    /// Responses older than this are ignored.
    private(set) var cutoff: TimeInterval

    init(cutoff: TimeInterval) {
        self.cutoff = cutoff
    }

    var hasFiles: Bool { !files.isEmpty }

    // MARK: Reading

    /// Reads whatever was appended to the transcript at `path` since the last call.
    func ingestFile(at path: String) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value else { return }
        let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        var state = files[path] ?? FileState(sessionID: stem)
        if size < state.offset { state = FileState(sessionID: stem) }   // rewritten: read again
        guard size > state.offset, let handle = FileHandle(forReadingAtPath: path) else {
            files[path] = state
            return
        }
        defer { try? handle.close() }
        do { try handle.seek(toOffset: state.offset) } catch { return }

        var carry: [UInt8] = []
        var consumed = state.offset
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            var buffer = carry
            buffer.append(contentsOf: chunk)
            var lineStart = 0
            buffer.withUnsafeBufferPointer { p in
                guard let base = p.baseAddress else { return }
                while lineStart < p.count, let nl = memchr(base + lineStart, 0x0A, p.count - lineStart) {
                    let lineEnd = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(nl))
                    if lineEnd > lineStart { ingestLine(p, lineStart, lineEnd, &state) }
                    lineStart = lineEnd + 1
                }
            }
            consumed += UInt64(chunk.count)
            carry = Array(buffer[lineStart...])
            if carry.count > 32 << 20 { carry = [] }   // a runaway line: skip it
        }
        flushPending()
        state.offset = consumed - UInt64(carry.count)   // an unfinished last line is read next time
        files[path] = state
    }

    private func ingestLine(_ p: ByteScan.Bytes, _ s: Int, _ e: Int, _ file: inout FileState) {
        guard let m = ByteScan.find(P.message, in: p, from: s, to: e) else {
            ingestMetaLine(p, s, e, file)
            return
        }
        let msgStart = m + P.message.count - 1   // the "{"
        guard let msgEnd = ByteScan.objectEnd(in: p, from: msgStart, to: e),
              let role = ByteScan.stringRange(after: P.role, in: p, from: msgStart, to: msgEnd) else { return }
        let isAssistant = Self.equal(p, role, P.assistant)
        let sessionID = ByteScan.string(after: P.sessionID, in: p, from: s, to: msgStart, maxBytes: 80) ?? file.sessionID
        let time = ByteScan.stringRange(after: P.timestamp, in: p, from: msgEnd, to: e)
            .flatMap { Clock.epoch(iso: p, $0.lowerBound, $0.upperBound) }

        var session = sessions[sessionID] ?? Session(id: sessionID)
        if let time {
            if session.started == 0 || time < session.started { session.started = time }
            if time > session.lastActivity { session.lastActivity = time }
        }
        if session.directory == nil {
            session.directory = ByteScan.string(after: P.cwd, in: p, from: s, to: msgStart, maxBytes: 1024)
        }

        var response: Response?
        if isAssistant {
            session.awaitingUser = !ByteScan.contains(P.toolUse, in: p, from: msgStart, to: msgEnd)
            if let usage = ByteScan.object(after: P.usage, in: p, from: msgStart, to: msgEnd, last: true),
               case let tokens = Self.tokens(from: usage), tokens.total > 0, let time {
                let model = ByteScan.string(after: P.model, in: p, from: msgStart, to: msgEnd, maxBytes: 100) ?? "unknown"
                let id = ByteScan.stringRange(after: P.id, in: p, from: msgStart, to: msgEnd)
                let request = ByteScan.stringRange(after: P.requestID, in: p, from: msgEnd, to: e)
                response = Response(key: id.map { Self.key(p, $0, request) }, model: model, tokens: tokens,
                                    fast: (usage["speed"] as? String) == "fast", time: time, session: sessionID)
                session.model = ClaudePricing.displayName(for: model)
            }
        } else {
            session.awaitingUser = false
            if let branch = ByteScan.string(after: P.branch, in: p, from: s, to: msgStart, maxBytes: 200), !branch.isEmpty {
                session.branch = branch
            }
            if session.firstPrompt == nil, session.customTitle == nil,
               !ByteScan.contains(P.toolUseID, in: p, from: msgStart, to: msgEnd),
               !ByteScan.contains(P.isMeta, in: p, from: s, to: e) {
                let text = ByteScan.string(after: P.contentString, in: p, from: msgStart, to: msgEnd, maxBytes: 400)
                    ?? ByteScan.string(after: P.text, in: p, from: msgStart, to: msgEnd, maxBytes: 400)
                session.firstPrompt = text.flatMap(Self.cleanPrompt)
            }
        }
        sessions[sessionID] = session

        guard let response else { return }
        if let key = response.key, let held = pending, held.key == key {
            if response.tokens.output > held.tokens.output { pending = response }
        } else {
            flushPending()
            if response.key == nil { record(response) } else { pending = response }
        }
    }

    /// Lines without a message: titles from /rename and summaries of resumed conversations.
    private func ingestMetaLine(_ p: ByteScan.Bytes, _ s: Int, _ e: Int, _ file: FileState) {
        guard e - s < 16_384 else { return }
        if let title = ByteScan.string(after: P.customTitle, in: p, from: s, to: e, maxBytes: 300), !title.isEmpty {
            let id = ByteScan.string(after: P.sessionID, in: p, from: s, to: e, maxBytes: 80) ?? file.sessionID
            sessions[id, default: Session(id: id)].customTitle = title
        } else if ByteScan.contains(P.summaryType, in: p, from: s, to: e),
                  let text = ByteScan.string(after: P.summaryText, in: p, from: s, to: e, maxBytes: 300), !text.isEmpty {
            if sessions[file.sessionID]?.summary == nil {
                sessions[file.sessionID, default: Session(id: file.sessionID)].summary = text
            }
        }
    }

    private func flushPending() {
        guard let r = pending else { return }
        pending = nil
        if let key = r.key, !seen.insert(key).inserted { return }
        record(r)
    }

    private func record(_ r: Response) {
        guard r.time >= cutoff else { return }
        let cost = ClaudePricing.cost(model: r.model, tokens: r.tokens, fast: r.fast)
        let t = UsageTotals(tokens: r.tokens, cost: cost, messages: 1)
        days[Clock.localDayKey(r.time), default: [:]][r.model, default: UsageTotals()] += t
        hours[Int(r.time / 3600), default: UsageTotals()] += t
        sessions[r.session, default: Session(id: r.session)].totals += t
    }

    /// Forgets totals that fell out of the 31-day window.
    func prune(now: TimeInterval) {
        cutoff = now - 31 * 86400
        let dayCut = Clock.localDayKey(cutoff)
        days = days.filter { $0.key >= dayCut }
        let hourCut = Int(now / 3600) - 8 * 24
        hours = hours.filter { $0.key >= hourCut }
        sessions = sessions.filter { $0.value.lastActivity == 0 || $0.value.lastActivity >= cutoff }
    }

    // MARK: Results

    func snapshot(now: Date = Date(), calendar: Calendar = .current) -> ClaudeUsageSnapshot {
        var snap = ClaudeUsageSnapshot()
        snap.hasClaudeCode = hasFiles
        let today = calendar.startOfDay(for: now)
        var models: [String: UsageTotals] = [:]
        var daily: [DailyUsage] = []
        for back in 0..<30 {
            guard let day = calendar.date(byAdding: .day, value: -back, to: today) else { continue }
            let key = Clock.localDayKey(day.timeIntervalSince1970 + 12 * 3600)
            var total = UsageTotals()
            for (model, t) in days[key] ?? [:] {
                total += t
                if back < 7 { models[ClaudePricing.displayName(for: model), default: UsageTotals()] += t }
            }
            if back == 0 { snap.today = total }
            if back < 7 {
                snap.week += total
                daily.append(DailyUsage(day: day, totals: total))
            }
            snap.month += total
        }
        snap.daily = daily.reversed()
        snap.models = models.map { ModelUsage(model: $0.key, totals: $0.value) }.sorted {
            $0.totals.cost != $1.totals.cost ? $0.totals.cost > $1.totals.cost
                : $0.totals.tokens.total > $1.totals.tokens.total
        }
        let hour = Int(now.timeIntervalSince1970 / 3600)
        for h in (hour - 4)...hour {
            if let t = hours[h] { snap.last5Hours += t }
        }
        let weekAgo = now.timeIntervalSince1970 - 7 * 86400
        snap.sessions = sessions.values
            .filter { $0.lastActivity >= weekAgo }
            .sorted { $0.lastActivity > $1.lastActivity }
            .prefix(20)
            .map(Self.publicSession)
        return snap
    }

    private static func publicSession(_ s: Session) -> SessionUsage {
        let project = s.directory.map { ($0 as NSString).lastPathComponent } ?? ""
        return SessionUsage(
            id: s.id,
            title: s.customTitle ?? s.summary ?? s.firstPrompt ?? (project.isEmpty ? "Session" : project),
            project: project,
            directory: s.directory,
            branch: s.branch,
            model: s.model,
            started: Date(timeIntervalSince1970: s.started),
            lastActivity: Date(timeIntervalSince1970: s.lastActivity),
            totals: s.totals,
            awaitingUser: s.awaitingUser)
    }

    // MARK: Helpers

    static func tokens(from u: [String: Any]) -> TokenCounts {
        func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }
        var t = TokenCounts(input: int(u["input_tokens"]), output: int(u["output_tokens"]),
                            cacheRead: int(u["cache_read_input_tokens"]))
        t.cacheWrite5m = int(u["cache_creation_input_tokens"])
        if let split = u["cache_creation"] as? [String: Any] {
            let w5 = int(split["ephemeral_5m_input_tokens"]), w1 = int(split["ephemeral_1h_input_tokens"])
            if w5 + w1 > 0 {
                t.cacheWrite5m = w5
                t.cacheWrite1h = w1
            }
        }
        return t
    }

    /// First line of a typed prompt, or nil for command wrappers and system text.
    static func cleanPrompt(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("<"), !trimmed.hasPrefix("Caveat:"),
              !trimmed.hasPrefix("[Request interrupted") else { return nil }
        let line = trimmed.prefix { $0 != "\n" }
        return line.count > 90 ? String(line.prefix(89)) + "…" : String(line)
    }

    private static func key(_ p: ByteScan.Bytes, _ id: Range<Int>, _ request: Range<Int>?) -> Int {
        var h = Hasher()
        h.combine(bytes: UnsafeRawBufferPointer(ByteScan.Bytes(rebasing: p[id])))
        h.combine(UInt8(0x1F))
        if let request { h.combine(bytes: UnsafeRawBufferPointer(ByteScan.Bytes(rebasing: p[request]))) }
        return h.finalize()
    }

    private static func equal(_ p: ByteScan.Bytes, _ r: Range<Int>, _ word: [UInt8]) -> Bool {
        guard r.count == word.count else { return false }
        for (i, b) in word.enumerated() where p[r.lowerBound + i] != b { return false }
        return true
    }

    private enum P {
        static let message = Array(#""message":{"#.utf8)
        static let role = Array(#""role":""#.utf8)
        static let assistant = Array("assistant".utf8)
        static let usage = Array(#""usage":"#.utf8)
        static let model = Array(#""model":""#.utf8)
        static let id = Array(#""id":""#.utf8)
        static let requestID = Array(#""requestId":""#.utf8)
        static let timestamp = Array(#""timestamp":""#.utf8)
        static let sessionID = Array(#""sessionId":""#.utf8)
        static let cwd = Array(#""cwd":""#.utf8)
        static let branch = Array(#""gitBranch":""#.utf8)
        static let toolUse = Array(#""type":"tool_use""#.utf8)
        static let toolUseID = Array(#""tool_use_id""#.utf8)
        static let isMeta = Array(#""isMeta":true"#.utf8)
        static let contentString = Array(#""content":""#.utf8)
        static let text = Array(#""text":""#.utf8)
        static let summaryType = Array(#""type":"summary""#.utf8)
        static let summaryText = Array(#""summary":""#.utf8)
        static let customTitle = Array(#""customTitle":""#.utf8)
    }
}
