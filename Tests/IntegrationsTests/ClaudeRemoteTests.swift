import XCTest
@testable import Integrations

final class ClaudeRemoteTests: XCTestCase {
    private func day(_ date: Date, _ calendar: Calendar) -> Int {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return c.year! * 10_000 + c.month! * 100 + c.day!
    }

    func testMergingAddsTheOtherDevicesUsage() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Pacific/Auckland")!
        let now = Date(timeIntervalSince1970: 1_796_679_853)   // 2026-12-08 10:44 in Auckland
        let today = calendar.startOfDay(for: now)
        var local = ClaudeUsageSnapshot()
        local.today = UsageTotals(tokens: TokenCounts(input: 100, output: 10), cost: 1, messages: 1)
        local.week = local.today
        local.month = local.today
        local.daily = (0..<7).reversed().map {
            DailyUsage(day: calendar.date(byAdding: .day, value: -$0, to: today)!, totals: $0 == 0 ? local.today : UsageTotals())
        }

        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let hour = Int(now.timeIntervalSince1970 / 3600)
        let remote = RemoteClaudeUsage(
            device: "DESKTOP",
            hasClaudeCode: true,
            days: [.init(key: day(today, calendar), model: "claude-opus-5-5", tokens: TokenCounts(input: 5, output: 50), messages: 2),
                   .init(key: day(yesterday, calendar), model: "claude-sonnet-5-5", tokens: TokenCounts(input: 1, output: 9), messages: 1),
                   .init(key: 19_990_101, model: "claude-opus-5-5", tokens: TokenCounts(input: 1, output: 1), messages: 1)],
            hours: [.init(key: hour, model: "claude-opus-5-5", tokens: TokenCounts(input: 5, output: 50), messages: 2),
                    .init(key: hour - 9, model: "claude-opus-5-5", tokens: TokenCounts(input: 1, output: 1), messages: 1)],
            sessions: [.init(id: "abc", project: "robotics", model: "claude-opus-5-5", started: now.addingTimeInterval(-600),
                             lastActivity: now.addingTimeInterval(-30), awaitingUser: false,
                             tokens: TokenCounts(input: 5, output: 50), messages: 2)],
            limits: ClaudePlanLimits(fiveHour: .init(usedPercent: 40, resetsAt: now.addingTimeInterval(3600)), sevenDay: nil,
                                     reportedAt: now.addingTimeInterval(-60)))

        let merged = local.merging(remote, now: now, calendar: calendar)
        XCTAssertEqual(merged.today.tokens.total, 110 + 55)
        XCTAssertEqual(merged.week.tokens.total, 110 + 55 + 10)
        XCTAssertEqual(merged.month.tokens.total, 110 + 55 + 10)   // the 1999 bucket is too old
        XCTAssertEqual(merged.last5Hours.tokens.total, 55)
        XCTAssertEqual(merged.daily.last?.totals.tokens.total, 165)
        XCTAssertEqual(merged.daily[5].totals.tokens.total, 10)
        XCTAssertEqual(merged.sessions.first?.device, "DESKTOP")
        XCTAssertEqual(merged.sessions.first?.title, "robotics")
        XCTAssertEqual(merged.limits?.fiveHour?.usedPercent, 40)
        XCTAssertEqual(merged.limitsDevice, "DESKTOP")
        XCTAssertEqual(merged.devices, ["DESKTOP"])
        XCTAssertGreaterThan(merged.today.cost, 1)

        // Our own newer limits win.
        local.limits = ClaudePlanLimits(fiveHour: .init(usedPercent: 10, resetsAt: nil), sevenDay: nil, reportedAt: now)
        let ours = local.merging(remote, now: now, calendar: calendar)
        XCTAssertEqual(ours.limits?.fiveHour?.usedPercent, 10)
        XCTAssertNil(ours.limitsDevice)
    }
}
