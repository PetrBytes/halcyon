import XCTest
@testable import FanControlCore

final class SMCCodecTests: XCTestCase {
    func testFourCC() {
        XCTAssertEqual(FourCC.from("TC0P"), 0x5443_3050)
        XCTAssertEqual(FourCC.string(0x5443_3050), "TC0P")
        XCTAssertEqual(FourCC.from("ui8"), FourCC.from("ui8 "))
    }

    func testFloatLittleEndian() {
        // 1500.0f = 0x44BB8000, stored little-endian.
        XCTAssertEqual(SMCCodec.decode(type: "flt ", bytes: [0x00, 0x80, 0xBB, 0x44]), 1500)
        XCTAssertEqual(SMCCodec.encode(1500, type: "flt ", size: 4), [0x00, 0x80, 0xBB, 0x44])
    }

    func testFixedPoint() {
        // fpe2: 14.2 unsigned big-endian. 2000 rpm -> 8000 = 0x1F40
        XCTAssertEqual(SMCCodec.encode(2000, type: "fpe2", size: 2), [0x1F, 0x40])
        XCTAssertEqual(SMCCodec.decode(type: "fpe2", bytes: [0x1F, 0x40]), 2000)
        // sp78: signed 8.8. 55.25 -> 0x3740
        XCTAssertEqual(SMCCodec.decode(type: "sp78", bytes: [0x37, 0x40]), 55.25)
        XCTAssertEqual(SMCCodec.decode(type: "sp78", bytes: [0xFF, 0x00]), -1)
    }

    func testIntegers() {
        XCTAssertEqual(SMCCodec.decode(type: "ui16", bytes: [0x01, 0x02]), 258)
        XCTAssertEqual(SMCCodec.decode(type: "ui32", bytes: [0, 0, 0x04, 0xD2]), 1234)
        XCTAssertEqual(SMCCodec.encode(3, type: "ui16", size: 2), [0, 3])
        XCTAssertEqual(SMCCodec.encode(1, type: "ui8 ", size: 1), [1])
        XCTAssertNil(SMCCodec.decode(type: "{fds", bytes: [1, 2, 3]))
    }

    func testParamLayout() {
        var p = SMCParam()
        p.key = FourCC.from("F0Tg")
        p.dataSize = 4
        p.command = SMCParam.Command.writeKey.rawValue
        p.data32 = 7
        p.bytes = [1, 2, 3, 4]
        XCTAssertEqual(p.raw.count, 80)
        XCTAssertEqual(Array(p.raw[0..<4]), [0x67, 0x54, 0x30, 0x46]) // "F0Tg" native little-endian
        XCTAssertEqual(p.raw[28], 4)
        XCTAssertEqual(p.raw[42], 6)
        XCTAssertEqual(p.raw[44], 7)
        XCTAssertEqual(Array(p.raw[48..<52]), [1, 2, 3, 4])
    }
}

final class FanControllerTests: XCTestCase {
    func testReadAppleSilicon() {
        let fc = FanController(smc: FakeSMC.appleSilicon())
        let fans = fc.fans()
        XCTAssertEqual(fans.count, 2)
        XCTAssertEqual(fans[0].name, "Left fan")
        XCTAssertEqual(fans[0].currentRPM, 1500)
        XCTAssertEqual(fans[0].maxRPM, 5800)
        XCTAssertFalse(fans[0].isManual)
    }

    func testManualAndAutoM1() throws {
        let smc = FakeSMC.appleSilicon()
        let fc = FanController(smc: smc)
        try fc.setManual(1, rpm: 99999)
        XCTAssertEqual(try smc.readDouble("F1Md"), 1)
        XCTAssertEqual(try smc.readDouble("F1Tg"), 5800) // clamped
        XCTAssertTrue(fc.fans()[1].isManual)
        try fc.setAuto(1)
        XCTAssertEqual(try smc.readDouble("F1Md"), 0)
    }

    func testM3NeedsFtstUnlock() throws {
        let smc = FakeSMC.appleSilicon(m3: true)
        let fc = FanController(smc: smc)
        fc.unlockRetryInterval = 0.001
        try fc.setManual(0, rpm: 3000)
        XCTAssertEqual(try smc.readDouble("Ftst"), 1)
        XCTAssertEqual(try smc.readDouble("F0Md"), 1)
        XCTAssertEqual(try smc.readDouble("F0Tg"), 3000)
        fc.setAllAuto()
        XCTAssertEqual(try smc.readDouble("Ftst"), 0)
        XCTAssertEqual(try smc.readDouble("F0Md"), 0)
    }

    func testFtstStaysWhileOtherFanManual() throws {
        let smc = FakeSMC.appleSilicon(m3: true)
        let fc = FanController(smc: smc)
        fc.unlockRetryInterval = 0.001
        try fc.setManual(0, rpm: 3000)
        try fc.setManual(1, rpm: 3000)
        try fc.setAuto(0)
        XCTAssertEqual(try smc.readDouble("Ftst"), 1)
        try fc.setAuto(1)
        XCTAssertEqual(try smc.readDouble("Ftst"), 0)
    }

    func testIntelForceBits() throws {
        let smc = FakeSMC.intel()
        let fc = FanController(smc: smc)
        XCTAssertTrue(fc.usesForceBits)
        XCTAssertEqual(fc.fans()[0].name, "Fan")
        try fc.setManual(0, rpm: 100) // below min
        XCTAssertEqual(try smc.readDouble("FS! "), 1)
        XCTAssertEqual(try smc.readDouble("F0Tg"), 1300)
        try fc.setAuto(0)
        XCTAssertEqual(try smc.readDouble("FS! "), 0)
    }

    func testUnknownFan() {
        let fc = FanController(smc: FakeSMC.appleSilicon())
        XCTAssertThrowsError(try fc.setManual(5, rpm: 2000))
    }

    func testSensorReader() {
        let smc = FakeSMC.appleSilicon()
        let r = SensorReader(smc: smc)
        let first = r.sensors()
        XCTAssertNil(first.first { $0.id == "Tzzz" })
        // Nothing has moved yet, so nothing is trusted and there is no aggregate.
        XCTAssertFalse(first.contains { $0.isReliable && !$0.isVirtual })
        XCTAssertNil(first.first { $0.id == "virtual.cpu.max" })
        smc.set("Tp01", "flt ", 4, 62)   // was 61.5
        _ = r.sensors()
        // One step isn't enough: a limit key can step once at boot and then hold.
        XCTAssertNil(r.sensors().first { $0.id == "virtual.cpu.max" })
        smc.set("Tp01", "flt ", 4, 61.75)
        let s = r.sensors()
        XCTAssertEqual(s.first { $0.id == "virtual.cpu.max" }?.celsius, 61.75)
        XCTAssertEqual(s.first?.isVirtual, true)
        XCTAssertEqual(r.hottestCPUorGPU(), 61.75)
        let intel = SensorReader(smc: FakeSMC.intel()).sensors()
        XCTAssertEqual(intel.first { $0.id == "TC0P" }?.name, "CPU Proximity")
    }

    /// M2 Pro: Tf06 reads a constant 118.97 °C. It must never become the "hottest" sensor.
    func testConstantKeyIsIgnored() {
        let smc = FakeSMC.appleSilicon()
        smc.set("Tf06", "flt ", 4, 118.96875)
        let r = SensorReader(smc: smc)
        for i in 0..<5 {
            smc.set("Tp01", "flt ", 4, 60 + Double(i) * 0.1)
            _ = r.sensors()
        }
        let s = r.sensors()
        XCTAssertEqual(s.first { $0.id == "Tf06" }?.isReliable, false)
        XCTAssertEqual(s.first { $0.id == "Tp01" }?.isReliable, true)
        XCTAssertEqual(s.first { $0.id == "virtual.all.max" }?.celsius ?? 0, 60.4, accuracy: 0.01)
        XCTAssertEqual(r.hottestCPUorGPU() ?? 0, 60.4, accuracy: 0.01)
    }

    /// After a restart Tf06 can step from one constant to another (119 -> 98 °C) and hold.
    /// A single step must not make it a trusted temperature.
    func testKeyThatStepsOnceIsIgnored() {
        let smc = FakeSMC.appleSilicon()
        smc.set("Tf06", "flt ", 4, 118.96875)
        let r = SensorReader(smc: smc)
        for i in 0..<40 {
            if i == 2 { smc.set("Tf06", "flt ", 4, 98.0) }
            smc.set("Tp01", "flt ", 4, 55 + Double(i % 4) * 0.25)
            _ = r.sensors()
        }
        let s = r.sensors()
        XCTAssertEqual(s.first { $0.id == "Tf06" }?.isReliable, false)
        XCTAssertLessThan(r.hottestCPUorGPU() ?? 0, 60)
        XCTAssertLessThan(s.first { $0.id == SensorCatalog.cpuSensorID }?.celsius ?? 0, 60)
    }

    func testSensorDecodesWithoutReliabilityField() throws {
        let json = #"{"id":"Tp01","name":"x","celsius":50,"group":"cpu","isVirtual":false}"#
        let s = try JSONDecoder().decode(Sensor.self, from: Data(json.utf8))
        XCTAssertTrue(s.isReliable)
    }
}

final class HelperProtocolTests: XCTestCase {
    func testRoundTrip() throws {
        let r = HelperRequest(cmd: .setTarget, fan: 1, rpm: 2500)
        let d = try JSONEncoder().encode(r)
        XCTAssertEqual(try JSONDecoder().decode(HelperRequest.self, from: d), r)
        let json = #"{"cmd":"setAllAuto"}"#
        XCTAssertEqual(try JSONDecoder().decode(HelperRequest.self, from: Data(json.utf8)).cmd, .setAllAuto)
    }

    func testLidAwakeRequest() throws {
        let r = HelperRequest(cmd: .setLidAwake, on: true)
        XCTAssertEqual(try JSONDecoder().decode(HelperRequest.self, from: JSONEncoder().encode(r)), r)
        let json = #"{"cmd":"setLidAwake","on":false}"#
        let decoded = try JSONDecoder().decode(HelperRequest.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.cmd, .setLidAwake)
        XCTAssertEqual(decoded.on, false)
    }

    func testLidAwakeLeaseRunsOutWithoutRenewal() {
        let start = Date(timeIntervalSince1970: 1_000)
        var lease = LidAwakeLease()
        XCTAssertFalse(lease.isHeld)
        lease.set(true, now: start)
        XCTAssertTrue(lease.isHeld)
        // Renewed every 30 s: never runs out.
        for tick in 1...10 {
            let now = start.addingTimeInterval(Double(tick) * 30)
            XCTAssertFalse(lease.expire(now: now))
            lease.set(true, now: now)
        }
        // The app stopped renewing (quit, crash): the Mac may sleep again after the lease.
        let last = start.addingTimeInterval(300)
        XCTAssertFalse(lease.expire(now: last.addingTimeInterval(HelperProtocol.lidAwakeLease - 1)))
        XCTAssertTrue(lease.expire(now: last.addingTimeInterval(HelperProtocol.lidAwakeLease)))
        XCTAssertFalse(lease.isHeld)
        XCTAssertFalse(lease.expire(now: last.addingTimeInterval(1_000)), "expires once")
    }

    func testLidAwakeLeaseEndsWhenTurnedOff() {
        var lease = LidAwakeLease()
        lease.set(true)
        lease.set(false)
        XCTAssertFalse(lease.isHeld)
        XCTAssertFalse(lease.expire(now: .distantFuture))
    }

    #if os(macOS)
    func testShellQuoting() {
        XCTAssertEqual(HelperInstaller.shellQuote("/Applications/My App.app/x"), "'/Applications/My App.app/x'")
        XCTAssertEqual(HelperInstaller.shellQuote("it's"), "'it'\\''s'")
        XCTAssertEqual(HelperInstaller.appleScriptEscape("a\"b\\c"), "a\\\"b\\\\c")
    }
    #endif
}
