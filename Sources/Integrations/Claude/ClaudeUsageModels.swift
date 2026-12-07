import Foundation

/// Token counts as Claude Code's transcripts report them.
public struct TokenCounts: Equatable, Hashable, Sendable {
    public var input = 0
    public var output = 0
    public var cacheWrite5m = 0
    public var cacheWrite1h = 0
    public var cacheRead = 0

    public init() {}

    public init(input: Int, output: Int, cacheWrite5m: Int = 0, cacheWrite1h: Int = 0, cacheRead: Int = 0) {
        self.input = input
        self.output = output
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
        self.cacheRead = cacheRead
    }

    public var cacheWrite: Int { cacheWrite5m + cacheWrite1h }
    /// Everything the model read or wrote, cache included.
    public var total: Int { input + output + cacheWrite + cacheRead }
    /// Prompt tokens of one request (what tiered prices look at).
    public var prompt: Int { input + cacheWrite + cacheRead }

    public static func += (l: inout TokenCounts, r: TokenCounts) {
        l.input += r.input
        l.output += r.output
        l.cacheWrite5m += r.cacheWrite5m
        l.cacheWrite1h += r.cacheWrite1h
        l.cacheRead += r.cacheRead
    }
}

/// Tokens plus their estimated cost.
public struct UsageTotals: Equatable, Sendable {
    public var tokens = TokenCounts()
    /// US dollars at API list prices. On a Pro or Max plan this is what the same usage would
    /// cost through the API, not what you pay.
    public var cost: Double = 0
    /// Model responses counted.
    public var messages = 0

    public init() {}

    public init(tokens: TokenCounts, cost: Double, messages: Int) {
        self.tokens = tokens
        self.cost = cost
        self.messages = messages
    }

    public static func += (l: inout UsageTotals, r: UsageTotals) {
        l.tokens += r.tokens
        l.cost += r.cost
        l.messages += r.messages
    }
}

public struct DailyUsage: Identifiable, Equatable, Sendable {
    /// Local midnight of the day.
    public let day: Date
    public var totals: UsageTotals
    public var id: Date { day }
}

public struct ModelUsage: Identifiable, Equatable, Sendable {
    /// Display name, e.g. "Opus 5.5".
    public let model: String
    public var totals: UsageTotals
    public var id: String { model }
}

/// One Claude Code session (one conversation), from its transcript.
public struct SessionUsage: Identifiable, Equatable, Sendable {
    public enum Activity: Sendable { case working, waitingForYou, idle }

    public let id: String
    public var title: String
    /// The folder Claude Code ran in, e.g. "halcyon".
    public var project: String
    public var directory: String?
    public var branch: String?
    /// Display name of the model used last, e.g. "Sonnet 5.5".
    public var model: String?
    public var started: Date
    public var lastActivity: Date
    public var totals: UsageTotals
    /// The last thing in the transcript is Claude's finished reply.
    public var awaitingUser: Bool
    /// Started from the Claude app rather than a terminal.
    public var fromClaudeApp = false
    /// Context window used, 0...100, while the status line hook is connected.
    public var contextPercent: Double?
    /// The device it ran on, when it wasn't this Mac (e.g. the paired PC's name).
    public var device: String?

    public func activity(now: Date = Date()) -> Activity {
        let quiet = now.timeIntervalSince(lastActivity)
        if awaitingUser { return quiet < 6 * 3600 ? .waitingForYou : .idle }
        return quiet < 5 * 60 ? .working : .idle
    }

    /// Worth listing as an open session (recent activity).
    public func isOpen(now: Date = Date()) -> Bool {
        now.timeIntervalSince(lastActivity) < 2 * 3600
    }
}

/// Plan usage limits, as Claude Code reports them to its status line.
public struct ClaudePlanLimits: Equatable, Sendable {
    public struct Window: Equatable, Sendable {
        /// 0...100
        public var usedPercent: Double
        public var resetsAt: Date?

        public init(usedPercent: Double, resetsAt: Date?) {
            self.usedPercent = usedPercent
            self.resetsAt = resetsAt
        }
    }

    public var fiveHour: Window?
    public var sevenDay: Window?
    /// When Claude Code last reported them.
    public var reportedAt: Date

    public init(fiveHour: Window?, sevenDay: Window?, reportedAt: Date) {
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.reportedAt = reportedAt
    }

    /// Drops windows that have already reset (their numbers no longer apply).
    public func current(now: Date = Date()) -> ClaudePlanLimits? {
        func live(_ w: Window?) -> Window? {
            guard let w else { return nil }
            if let r = w.resetsAt, r <= now { return nil }
            return w
        }
        let fresh = ClaudePlanLimits(fiveHour: live(fiveHour), sevenDay: live(sevenDay), reportedAt: reportedAt)
        return fresh.fiveHour == nil && fresh.sevenDay == nil ? nil : fresh
    }
}

/// Everything the Claude widget shows, computed off the main thread.
public struct ClaudeUsageSnapshot: Equatable, Sendable {
    /// Claude Code has written transcripts on this Mac.
    public var hasClaudeCode = false
    public var today = UsageTotals()
    /// The current and previous four clock hours (roughly a 5-hour plan window).
    public var last5Hours = UsageTotals()
    /// Today and the six days before it.
    public var week = UsageTotals()
    public var month = UsageTotals()
    /// The last 7 days, oldest first.
    public var daily: [DailyUsage] = []
    /// Models used in the last 7 days, most expensive first.
    public var models: [ModelUsage] = []
    /// Sessions active in the last 7 days, most recent first.
    public var sessions: [SessionUsage] = []
    public var limits: ClaudePlanLimits?
    /// The status line hook that reports plan limits is connected.
    public var hookInstalled = false
    /// Other devices whose usage is added in (the paired PC).
    public var devices: [String] = []
    /// The device the plan limits came from, when it wasn't this Mac.
    public var limitsDevice: String?

    public init() {}
    public static let empty = ClaudeUsageSnapshot()
}
