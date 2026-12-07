import XCTest
@testable import SystemMetrics

final class MetricHistoryTests: XCTestCase {
    func testKeepsOrderBeforeAndAfterWrapping() {
        var h = MetricHistory(capacity: 3)
        XCTAssertTrue(h.isEmpty)
        XCTAssertNil(h.last)
        h.append(1); h.append(2)
        XCTAssertEqual(h.values, [1, 2])
        XCTAssertEqual(h.last, 2)
        h.append(3); h.append(4); h.append(5)
        XCTAssertEqual(h.values, [3, 4, 5])
        XCTAssertEqual(h.last, 5)
        XCTAssertEqual(h.count, 3)
        XCTAssertEqual(h.peak, 5)
        h.removeAll()
        XCTAssertTrue(h.isEmpty)
        h.append(7)
        XCTAssertEqual(h.values, [7])
    }

    func testCapacityIsAtLeastOne() {
        var h = MetricHistory(capacity: 0)
        h.append(1); h.append(2)
        XCTAssertEqual(h.values, [2])
    }
}

final class SampleScheduleTests: XCTestCase {
    @MainActor
    func testSamplesOnlyWhileSubscribed() async throws {
        let schedule = SampleSchedule(every: .seconds(1))
        var ticks = 0
        var starts = 0, stops = 0
        schedule.onTick = { ticks += 1 }
        schedule.onStart = { starts += 1 }
        schedule.onStop = { stops += 1 }

        XCTAssertFalse(schedule.isActive)
        let a = schedule.subscribe()
        let b = schedule.subscribe()
        XCTAssertEqual(schedule.subscribers, 2)
        XCTAssertEqual(starts, 1)
        XCTAssertTrue(MetricsHeartbeat.shared.isRunning)

        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(ticks, 1, "the first sample is taken right away")

        a.cancel()
        a.cancel()   // cancelling twice is harmless
        XCTAssertEqual(schedule.subscribers, 1)
        b.cancel()
        XCTAssertFalse(schedule.isActive)
        XCTAssertEqual(stops, 1)
        XCTAssertFalse(MetricsHeartbeat.shared.isRunning, "no timer once nobody is watching")
    }

    @MainActor
    func testRoundsIntervalToWholeSeconds() {
        XCTAssertEqual(SampleSchedule(every: .milliseconds(200)).everyTicks, 1)
        XCTAssertEqual(SampleSchedule(every: .seconds(2)).everyTicks, 2)
        XCTAssertEqual(SampleSchedule(every: .milliseconds(2600)).everyTicks, 3)
    }
}
