import XCTest
@testable import FanControlEngine

final class CurveTests: XCTestCase {
    let curve = FanCurve(name: "t", points: [
        CurvePoint(temperature: 70, percent: 100),
        CurvePoint(temperature: 40, percent: 0),
    ], sensorIDs: ["cpu"], hysteresis: 0, responseTime: 0)

    func testPointsAreSorted() {
        XCTAssertEqual(curve.points.map(\.temperature), [40, 70])
    }

    func testInterpolation() {
        XCTAssertEqual(curve.percent(at: 30), 0)
        XCTAssertEqual(curve.percent(at: 55), 50, accuracy: 0.0001)
        XCTAssertEqual(curve.percent(at: 90), 100)
    }

    func testValuesClamped() {
        let c = FanCurve(name: "c", points: [CurvePoint(temperature: -5, percent: 150)])
        XCTAssertEqual(c.points[0].temperature, 0)
        XCTAssertEqual(c.points[0].percent, 100)
    }

    func testMix() {
        XCTAssertEqual(MixFunction.max.combine([1, 5, 3]), 5)
        XCTAssertEqual(MixFunction.min.combine([1, 5, 3]), 1)
        XCTAssertEqual(MixFunction.average.combine([1, 5, 3]), 3)
        XCTAssertNil(MixFunction.average.combine([]))
    }
}

final class ControllerTests: XCTestCase {
    let fan = FanInput(key: "0", minRPM: 1000, maxRPM: 5000)

    func profile(curve: FanCurve, mode: FanMode = .curve) -> Profile {
        Profile(name: "p", curves: [curve],
                fans: [FanSetting(fanKey: "0", mode: mode, fixedPercent: 25, curveID: curve.id)])
    }

    func testCurveMapsToRPM() {
        let c = FanCurve(name: "c", points: [CurvePoint(temperature: 40, percent: 0),
                                             CurvePoint(temperature: 80, percent: 100)],
                         sensorIDs: ["cpu"], hysteresis: 0, responseTime: 0)
        let cmds = CurveController().tick(profile: profile(curve: c), readings: ["cpu": 60], fans: [fan])
        XCTAssertEqual(cmds, [.target(fanKey: "0", rpm: 3000, percent: 50)])
    }

    func testZeroPercentHandsFanBackToMacOS() {
        let c = FanCurve(name: "c", points: [CurvePoint(temperature: 50, percent: 0),
                                             CurvePoint(temperature: 80, percent: 100)],
                         sensorIDs: ["cpu"], hysteresis: 0, responseTime: 0)
        let ctl = CurveController()
        XCTAssertEqual(ctl.tick(profile: profile(curve: c), readings: ["cpu": 45], fans: [fan]),
                       [.auto(fanKey: "0")])
        XCTAssertEqual(ctl.tick(profile: profile(curve: c), readings: ["cpu": 65], fans: [fan]),
                       [.target(fanKey: "0", rpm: 3000, percent: 50)])
    }

    func testFixedAndAuto() {
        let c = FanCurve.defaultCurve(sensorIDs: ["cpu"])
        XCTAssertEqual(CurveController().tick(profile: profile(curve: c, mode: .fixed), readings: [:], fans: [fan]),
                       [.target(fanKey: "0", rpm: 2000, percent: 25)])
        XCTAssertEqual(CurveController().tick(profile: profile(curve: c, mode: .auto), readings: [:], fans: [fan]),
                       [.auto(fanKey: "0")])
    }

    func testMissingSensorFallsBackToAuto() {
        let c = FanCurve.defaultCurve(sensorIDs: ["gone"])
        let cmds = CurveController().tick(profile: profile(curve: c), readings: ["cpu": 60], fans: [fan])
        XCTAssertEqual(cmds, [.auto(fanKey: "0")])
    }

    func testEmergencyOverride() {
        var p = profile(curve: FanCurve.defaultCurve(sensorIDs: ["cpu"]), mode: .fixed)
        p.emergencyTemperature = 90
        let ctl = CurveController()
        XCTAssertEqual(ctl.tick(profile: p, readings: ["cpu": 95], fans: [fan]),
                       [.target(fanKey: "0", rpm: 5000, percent: 100)])
        XCTAssertTrue(ctl.emergencyActive)
    }

    func testEmergencyClearsOnlyWellBelowThreshold() {
        var p = profile(curve: FanCurve.defaultCurve(sensorIDs: ["cpu"]), mode: .fixed)
        p.emergencyTemperature = 95
        let ctl = CurveController()
        _ = ctl.tick(profile: p, readings: ["cpu": 96], fans: [fan])
        XCTAssertTrue(ctl.emergencyActive)
        _ = ctl.tick(profile: p, readings: ["cpu": 92], fans: [fan])
        XCTAssertTrue(ctl.emergencyActive, "stays on until 5 °C below the threshold")
        _ = ctl.tick(profile: p, readings: ["cpu": 89], fans: [fan])
        XCTAssertFalse(ctl.emergencyActive)
        _ = ctl.tick(profile: p, readings: ["cpu": 93], fans: [fan])
        XCTAssertFalse(ctl.emergencyActive, "doesn't come back on below the threshold")
    }

    func testUntrustedSensorCannotTriggerEmergency() {
        var p = profile(curve: FanCurve.defaultCurve(sensorIDs: ["cpu"]), mode: .fixed)
        p.emergencyTemperature = 95
        let ctl = CurveController()
        _ = ctl.tick(profile: p, readings: ["cpu": 50, "Tf06": 119], fans: [fan],
                     emergencySensorIDs: ["cpu"])
        XCTAssertFalse(ctl.emergencyActive)
        _ = ctl.tick(profile: p, readings: ["cpu": 96, "Tf06": 119], fans: [fan],
                     emergencySensorIDs: ["cpu"])
        XCTAssertTrue(ctl.emergencyActive)
    }

    func testHysteresis() {
        let c = FanCurve(name: "c", points: [CurvePoint(temperature: 40, percent: 0),
                                             CurvePoint(temperature: 80, percent: 100)],
                         sensorIDs: ["cpu"], hysteresis: 3, responseTime: 0)
        let p = profile(curve: c)
        let ctl = CurveController()
        let t0 = Date()
        _ = ctl.tick(profile: p, readings: ["cpu": 60], fans: [fan], now: t0)
        // Small drop: ignored.
        _ = ctl.tick(profile: p, readings: ["cpu": 58], fans: [fan], now: t0 + 1)
        XCTAssertEqual(ctl.curveTemperatures[c.id], 60)
        // Big drop: accepted.
        _ = ctl.tick(profile: p, readings: ["cpu": 56], fans: [fan], now: t0 + 2)
        XCTAssertEqual(ctl.curveTemperatures[c.id], 56)
        // Any rise: accepted immediately.
        _ = ctl.tick(profile: p, readings: ["cpu": 57], fans: [fan], now: t0 + 3)
        XCTAssertEqual(ctl.curveTemperatures[c.id], 57)
    }

    func testSmoothing() {
        let c = FanCurve(name: "c", points: [CurvePoint(temperature: 40, percent: 0),
                                             CurvePoint(temperature: 80, percent: 100)],
                         sensorIDs: ["cpu"], hysteresis: 0, responseTime: 2)
        let p = profile(curve: c)
        let ctl = CurveController()
        let t0 = Date()
        _ = ctl.tick(profile: p, readings: ["cpu": 40], fans: [fan], now: t0)
        XCTAssertEqual(ctl.curveOutputs[c.id], 0)
        _ = ctl.tick(profile: p, readings: ["cpu": 80], fans: [fan], now: t0 + 2)
        // One time constant: ~63 % of the way to 100.
        XCTAssertEqual(ctl.curveOutputs[c.id]!, 63.2, accuracy: 0.5)
    }
}

final class StoreTests: XCTestCase {
    func testRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("profiles.json")
        let store = ProfileStore(fileURL: url)
        XCTAssertNil(try store.load())
        let lib = ProfileLibrary.makeDefault(sensorIDs: ["cpu"])
        try store.save(lib)
        XCTAssertEqual(try store.load(), lib)
    }

    func testDuplicateRemapsCurveIDs() {
        let c = FanCurve.defaultCurve()
        let p = Profile(name: "a", curves: [c], fans: [FanSetting(fanKey: "0", mode: .curve, curveID: c.id)])
        let d = p.duplicated(name: "b")
        XCTAssertNotEqual(d.curves[0].id, c.id)
        XCTAssertEqual(d.fans[0].curveID, d.curves[0].id)
    }
}
