import XCTest
@testable import FanControlCore

final class SensorCatalogTests: XCTestCase {
    func testKnownAndPatternNames() {
        XCTAssertEqual(SensorCatalog.describe(key: "TC0P").group, .cpu)
        XCTAssertEqual(SensorCatalog.describe(key: "Tp01").name, "CPU Performance Core 01")
        XCTAssertEqual(SensorCatalog.describe(key: "Tg0f").group, .gpu)
    }

    func testFamilies() {
        XCTAssertEqual(SensorCatalog.family(key: "Tp0A"), "Performance cores")
        XCTAssertEqual(SensorCatalog.family(key: "Te05"), "Efficiency cores")
        XCTAssertEqual(SensorCatalog.family(key: "Tg0f"), "Graphics (GPU)")
        XCTAssertEqual(SensorCatalog.family(key: "Th01"), "Unlabelled (Th…)")
    }

    func testColdChipReadingIsIgnored() {
        let smc = FakeSMC.appleSilicon()
        smc.set("Tp0c", "flt ", 4, 5.3)   // M2 Pro: "core" key hovering at 5-8 °C
        let r = SensorReader(smc: smc)
        for i in 0..<3 {
            smc.set("Tp0c", "flt ", 4, 5.3 + Double(i))
            smc.set("Tp01", "flt ", 4, 60 + Double(i))
            _ = r.sensors()
        }
        let s = r.sensors()
        XCTAssertEqual(s.first { $0.id == "Tp0c" }?.isReliable, false)
        XCTAssertEqual(s.first { $0.id == "Tp01" }?.isReliable, true)
    }

    func testVirtualSensors() {
        let s = [Sensor(id: "Tp01", name: "a", celsius: 50, group: .cpu),
                 Sensor(id: "Tp02", name: "b", celsius: 70, group: .cpu),
                 Sensor(id: "TB0T", name: "c", celsius: 90, group: .battery)]
        let v = SensorCatalog.virtualSensors(from: s)
        XCTAssertEqual(v.first { $0.id == "virtual.cpu.max" }?.celsius, 70)
        XCTAssertEqual(v.first { $0.id == "virtual.all.max" }?.celsius, 70)
        XCTAssertNil(v.first { $0.id == "virtual.gpu.max" })
        XCTAssertEqual(v.first { $0.id == SensorCatalog.cpuSensorID }?.celsius, 65)  // no power: halfway
    }

    func testCPUTemperatureLeansToPeakWithPower() {
        let s = [Sensor(id: "Tp01", name: "a", celsius: 40, group: .cpu),
                 Sensor(id: "Tp02", name: "b", celsius: 40, group: .cpu),
                 Sensor(id: "Tp03", name: "c", celsius: 40, group: .cpu),
                 Sensor(id: "Tp04", name: "d", celsius: 100, group: .cpu)]
        func cpu(_ watts: Double) -> Double? {
            SensorCatalog.virtualSensors(from: s, powerWatts: watts).first { $0.id == SensorCatalog.cpuSensorID }?.celsius
        }
        XCTAssertEqual(cpu(3), 55)            // idle: the average
        XCTAssertEqual(cpu(40), 100)          // heavy load: the hottest core
        XCTAssertEqual(cpu(22.5) ?? 0, 77.5, accuracy: 0.001)
    }

    func testMockService() throws {
        let m = MockFanService()
        try m.setFanTarget(fanID: 0, rpm: 99999)
        XCTAssertEqual(try m.listFans()[0].targetRPM, 6000)
        try m.setAllAuto()
        XCTAssertFalse(try m.listFans()[0].isManual)
    }
}
