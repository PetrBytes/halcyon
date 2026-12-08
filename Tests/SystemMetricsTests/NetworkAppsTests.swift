import XCTest
@testable import SystemMetrics

final class NettopParserTests: XCTestCase {
    func testReadsProcessRows() {
        let text = """
        time,,bytes_in,bytes_out,
        10:31:02.123456,launchd.1,0,0,
        10:31:02.123456,Google Chrome He.4521,1048576,20480,
        10:31:02.123456,com.apple.WebKit.Networking.812,4096,512,
        """
        let rows = NettopParser.parse(text)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[1], NettopParser.Row(pid: 4521, name: "Google Chrome He", bytesIn: 1_048_576, bytesOut: 20_480))
        // Dots inside the name stay; only the last one separates the pid.
        XCTAssertEqual(rows[2].name, "com.apple.WebKit.Networking")
        XCTAssertEqual(rows[2].pid, 812)
    }

    func testSkipsHeadersAndBrokenLines() {
        XCTAssertTrue(NettopParser.parse("time,,bytes_in,bytes_out,\nnonsense\n10:00,nopid,1,2,\n").isEmpty)
        XCTAssertTrue(NettopParser.parse("").isEmpty)
    }
}

final class SpeedTestParseTests: XCTestCase {
    func testReadsNetworkQualityJSON() {
        let json = #"{"dl_throughput": 512000000, "ul_throughput": 48000000, "responsiveness": 1450, "base_rtt": 18.5, "interface_name": "en0"}"#
        let result = SpeedTestResult.parse(Data(json.utf8), date: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(result?.download, 512_000_000)
        XCTAssertEqual(result?.upload, 48_000_000)
        XCTAssertEqual(result?.responsiveness, 1450)
        XCTAssertEqual(result?.idleLatency, 18.5)
    }

    func testRejectsOutputWithoutThroughput() {
        XCTAssertNil(SpeedTestResult.parse(Data(#"{"error": "offline"}"#.utf8)))
        XCTAssertNil(SpeedTestResult.parse(Data("not json".utf8)))
    }
}
