import XCTest
@testable import HalcyonLink

final class SessionMessageTests: XCTestCase {
    func testSubscriptionCarriesRateAndClaude() throws {
        let data = try Wire.encode(Subscription(stats: true, claude: true, game: true, every: 5))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["t"] as? String, "sub")
        XCTAssertEqual(object["every"] as? Int, 5)
        XCTAssertEqual(object["claude"] as? Bool, true)
        XCTAssertEqual(object["game"] as? Bool, true)
        XCTAssertNil(object["audio"])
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

    func testHistoryKeepsSessionTotalsRangesAndGames() {
        var h = PCHistory()
        let start = Date(timeIntervalSince1970: 1_000)
        for k in 0..<3 {
            var s = PCStats()
            s.netRx = 1_000
            s.sysPower = 360
            s.temps = [PCSensor(n: "CPU", k: "c", v: 50 + Double(k) * 10)]
            s.disks = [PCDiskIO(i: 0, letters: "C:", r: 100, w: 0, a: 0.5, temp: nil)]
            h.append(s, info: nil, seconds: 1, at: start.addingTimeInterval(Double(k)))
        }
        // Three messages a second apart: the first counts one interval, the rest the time between.
        XCTAssertEqual(h.received, 3_000, accuracy: 0.001)
        XCTAssertEqual(h.energy, 0.3, accuracy: 0.0001)       // 360 W for 3 s
        XCTAssertEqual(h.ranges["CPU"]?.low, 50)
        XCTAssertEqual(h.ranges["CPU"]?.high, 70)
        XCTAssertEqual(h.disks[0]?.io.totalA ?? 0, 300, accuracy: 0.001)

        var g = PCGame(state: "playing")
        g.name = "One"
        g.fps = 120
        h.append(g)
        h.append(g)
        XCTAssertEqual(h.fps.count, 2)
        g.name = "Two"
        h.append(g)
        XCTAssertEqual(h.fps.count, 1, "another game starts its graphs afresh")
        h.append(PCGame(state: "idle"))
        XCTAssertEqual(h.fps.count, 1, "no frames while nothing is played")
    }
}
