import Foundation

/// Claude Code usage reported by another device (the paired Windows PC, through Halcyon
/// Link). Token counts per day, hour and session; the Mac prices them itself. The app turns
/// the link's message into this, so this module doesn't depend on the link.
public struct RemoteClaudeUsage: Equatable, Sendable {
    public struct Bucket: Equatable, Sendable {
        /// YYYYMMDD in the device's local time (days), or hours since 1970 (hours).
        public var key: Int
        public var model: String
        public var tokens: TokenCounts
        public var messages: Int

        public init(key: Int, model: String, tokens: TokenCounts, messages: Int) {
            self.key = key
            self.model = model
            self.tokens = tokens
            self.messages = messages
        }
    }

    public struct Session: Equatable, Sendable {
        public var id: String
        public var project: String
        public var model: String?
        public var started: Date
        public var lastActivity: Date
        public var awaitingUser: Bool
        public var tokens: TokenCounts
        public var messages: Int

        public init(id: String, project: String, model: String?, started: Date, lastActivity: Date,
                    awaitingUser: Bool, tokens: TokenCounts, messages: Int) {
            self.id = id
            self.project = project
            self.model = model
            self.started = started
            self.lastActivity = lastActivity
            self.awaitingUser = awaitingUser
            self.tokens = tokens
            self.messages = messages
        }
    }

    /// The device's name, e.g. "DESKTOP-ABC".
    public var device: String
    /// Claude Code has transcripts there.
    public var hasClaudeCode: Bool
    public var days: [Bucket]
    public var hours: [Bucket]
    public var sessions: [Session]
    public var limits: ClaudePlanLimits?

    public init(device: String, hasClaudeCode: Bool, days: [Bucket], hours: [Bucket], sessions: [Session],
                limits: ClaudePlanLimits?) {
        self.device = device
        self.hasClaudeCode = hasClaudeCode
        self.days = days
        self.hours = hours
        self.sessions = sessions
        self.limits = limits
    }
}

extension ClaudeUsageSnapshot {
    /// This snapshot with another device's usage added in: totals, the daily chart, models,
    /// sessions (marked with the device), and its plan limits when they are newer than ours.
    public func merging(_ remote: RemoteClaudeUsage, now: Date = Date(), calendar: Calendar = .current) -> ClaudeUsageSnapshot {
        var snap = self
        snap.hasClaudeCode = snap.hasClaudeCode || remote.hasClaudeCode
        let today = calendar.startOfDay(for: now)
        var dayIndex: [Int: Int] = [:]   // YYYYMMDD → days back
        for back in 0..<30 {
            guard let day = calendar.date(byAdding: .day, value: -back, to: today) else { continue }
            let c = calendar.dateComponents([.year, .month, .day], from: day)
            dayIndex[(c.year ?? 0) * 10_000 + (c.month ?? 0) * 100 + (c.day ?? 0)] = back
        }
        var models = Dictionary(uniqueKeysWithValues: snap.models.map { ($0.model, $0.totals) })
        for b in remote.days {
            guard let back = dayIndex[b.key] else { continue }
            let t = UsageTotals(tokens: b.tokens, cost: ClaudePricing.cost(model: b.model, tokens: b.tokens),
                                messages: b.messages)
            if back == 0 { snap.today += t }
            if back < 7 {
                snap.week += t
                models[ClaudePricing.displayName(for: b.model), default: UsageTotals()] += t
                if let day = calendar.date(byAdding: .day, value: -back, to: today),
                   let i = snap.daily.firstIndex(where: { calendar.isDate($0.day, inSameDayAs: day) }) {
                    snap.daily[i].totals += t
                }
            }
            snap.month += t
        }
        snap.models = models.map { ModelUsage(model: $0.key, totals: $0.value) }.sorted {
            $0.totals.cost != $1.totals.cost ? $0.totals.cost > $1.totals.cost
                : $0.totals.tokens.total > $1.totals.tokens.total
        }
        let hour = Int(now.timeIntervalSince1970 / 3600)
        for b in remote.hours where b.key > hour - 5 && b.key <= hour {
            snap.last5Hours += UsageTotals(tokens: b.tokens, cost: ClaudePricing.cost(model: b.model, tokens: b.tokens),
                                           messages: b.messages)
        }
        let weekAgo = now.addingTimeInterval(-7 * 86400)
        let theirs = remote.sessions.filter { $0.lastActivity >= weekAgo }.map { s -> SessionUsage in
            let cost = s.model.map { ClaudePricing.cost(model: $0, tokens: s.tokens) } ?? 0
            var usage = SessionUsage(id: "\(remote.device):\(s.id)", title: s.project.isEmpty ? "Session" : s.project,
                                     project: s.project, directory: nil, branch: nil,
                                     model: s.model.map { ClaudePricing.displayName(for: $0) },
                                     started: s.started, lastActivity: s.lastActivity,
                                     totals: UsageTotals(tokens: s.tokens, cost: cost, messages: s.messages),
                                     awaitingUser: s.awaitingUser)
            usage.device = remote.device
            return usage
        }
        snap.sessions = Array((snap.sessions + theirs).sorted { $0.lastActivity > $1.lastActivity }.prefix(20))
        if let theirs = remote.limits?.current(now: now),
           snap.limits == nil || theirs.reportedAt > (snap.limits?.reportedAt ?? .distantPast) {
            snap.limits = theirs
            snap.limitsDevice = remote.device
        }
        snap.devices.append(remote.device)
        return snap
    }
}
