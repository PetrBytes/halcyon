import XCTest
@testable import HalcyonLink

final class SessionMessageTests: XCTestCase {
    func testSubscriptionCarriesRateAndClaude() throws {
        let data = try Wire.encode(Subscription(stats: true, claude: true, every: 5))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["t"] as? String, "sub")
        XCTAssertEqual(object["every"] as? Int, 5)
        XCTAssertEqual(object["claude"] as? Bool, true)
        XCTAssertEqual(Subscription(every: 60).every, 10)
        XCTAssertEqual(Subscription(every: 0).every, 1)
        XCTAssertFalse(Subscription(claude: true).isEmpty)
    }

    func testDecodesWhatHalcyonLinkSends() throws {
        let stats = #"{"t":"stats","cpu":0.25,"cpuPower":45.5,"gpuPower":120,"sysTemp":41.2,"battery":0.8,"charging":true,"onAC":true}"#
        let s = try Wire.decode(PCStats.self, Data(stats.utf8))
        XCTAssertEqual(s.totalPower, 165.5)
        XCTAssertEqual(s.battery, 0.8)
        var whole = s
        whole.sysPower = 210
        XCTAssertEqual(whole.totalPower, 210)

        let claude = #"""
        {"t":"claude","shared":true,"has":true,"hook":false,
         "days":[{"d":20261207,"m":"claude-opus-5-5","i":10,"o":40,"w5":300,"r":6000,"n":2}],
         "hours":[{"h":499077,"m":"claude-opus-5-5","i":10,"o":40,"n":2}],
         "sessions":[{"id":"s1","p":"halcyon","m":"claude-opus-5-5","s":1796676000,"l":1796679600,"w":true,"i":10,"o":40,"n":2}],
         "limits":{"five":{"p":42,"r":1796683200},"at":1796679000},"future":"ignored"}
        """#
        let c = try Wire.decode(PCClaudeUsage.self, Data(claude.utf8))
        XCTAssertTrue(c.shared)
        XCTAssertEqual(c.days?.first?.w5, 300)
        XCTAssertNil(c.days?.first?.w1)
        XCTAssertEqual(c.sessions?.first?.p, "halcyon")
        XCTAssertEqual(c.limits?.five?.p, 42)
        XCTAssertNil(c.limits?.week)

        let off = try Wire.decode(PCClaudeUsage.self, Data(#"{"t":"claude","shared":false}"#.utf8))
        XCTAssertFalse(off.shared)
    }
}
