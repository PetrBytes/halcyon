import Foundation
import HalcyonLink
import Integrations

/// Feeds the paired PC's Claude Code usage into the Claude widget. While the widget is on
/// screen (and "Add the paired PC's Claude usage" is on) it keeps a light subscription to
/// the PC's `claude` message; the PC only answers if its owner turned sharing on there.
@MainActor
enum ClaudeRemoteBridge {
    private static var task: Task<Void, Never>?

    static func start() {
        ClaudeMonitor.shared.remoteSource = { on in set(on) }
        LinkSession.shared.onClaudeUsage = { usage in
            ClaudeMonitor.shared.setRemote(convert(usage, device: LinkSession.shared.info?.host
                                                       ?? LinkSession.shared.activePC?.name ?? "PC"))
        }
    }

    private static func set(_ on: Bool) {
        if on {
            guard task == nil else { return }
            task = Task { await LinkSession.shared.demand(Subscription(claude: true)) }
        } else {
            task?.cancel()
            task = nil
            ClaudeMonitor.shared.setRemote(nil)
        }
    }

    static func convert(_ usage: PCClaudeUsage?, device: String) -> RemoteClaudeUsage? {
        guard let usage, usage.shared else { return nil }
        func tokens(_ i: Int?, _ o: Int?, _ w5: Int?, _ w1: Int?, _ r: Int?) -> TokenCounts {
            TokenCounts(input: i ?? 0, output: o ?? 0, cacheWrite5m: w5 ?? 0, cacheWrite1h: w1 ?? 0, cacheRead: r ?? 0)
        }
        func bucket(_ b: PCClaudeUsage.Bucket, key: Int?) -> RemoteClaudeUsage.Bucket? {
            guard let key else { return nil }
            return RemoteClaudeUsage.Bucket(key: key, model: b.m, tokens: tokens(b.i, b.o, b.w5, b.w1, b.r), messages: b.n ?? 0)
        }
        let sessions = (usage.sessions ?? []).map { s in
            RemoteClaudeUsage.Session(id: s.id, project: s.p ?? "", model: s.m,
                                      started: Date(timeIntervalSince1970: s.s ?? 0),
                                      lastActivity: Date(timeIntervalSince1970: s.l ?? 0),
                                      awaitingUser: s.w ?? false, tokens: tokens(s.i, s.o, s.w5, s.w1, s.r),
                                      messages: s.n ?? 0)
        }
        var limits: ClaudePlanLimits?
        if let l = usage.limits {
            func window(_ w: PCClaudeUsage.Window?) -> ClaudePlanLimits.Window? {
                w.map { ClaudePlanLimits.Window(usedPercent: $0.p, resetsAt: $0.r.map { Date(timeIntervalSince1970: $0) }) }
            }
            limits = ClaudePlanLimits(fiveHour: window(l.five), sevenDay: window(l.week),
                                      reportedAt: Date(timeIntervalSince1970: l.at ?? Date().timeIntervalSince1970))
        }
        return RemoteClaudeUsage(device: device, hasClaudeCode: usage.has ?? false,
                                 days: (usage.days ?? []).compactMap { bucket($0, key: $0.d) },
                                 hours: (usage.hours ?? []).compactMap { bucket($0, key: $0.h) },
                                 sessions: sessions, limits: limits)
    }
}
