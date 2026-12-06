import XCTest
@testable import FanControlCore

final class SensorCatalogTests: XCTestCase {
    func testKnownAndPatternNames() {
        XCTAssertEqual(SensorCatalog.describe(key: "TC0P").group, .cpu)
        XCTAssertEqual(SensorCatalog.describe(key: "Tp01").name, "CPU Performance Core 01")
        XCTAssertEqual(SensorCatalog.describe(key: "Tg0f").group, .gpu)
    }

    func testVirtualSensors() {
        let s = [Sensor(id: "Tp01", name: "a", celsius: 50, group: .cpu),
                 Sensor(id: "Tp02", name: "b", celsius: 70, group: .cpu),
                 Sensor(id: "TB0T", name: "c", celsius: 90, group: .battery)]
        let v = SensorCatalog.virtualSensors(from: s)
        XCTAssertEqual(v.first { $0.id == "virtual.cpu.max" }?.celsius, 70)
        XCTAssertEqual(v.first { $0.id == "virtual.all.max" }?.celsius, 70)
        XCTAssertNil(v.first { $0.id == "virtual.gpu.max" })
    }

    func testMockService() throws {
        let m = MockFanService()
        try m.setFanTarget(fanID: 0, rpm: 99999)
        XCTAssertEqual(try m.listFans()[0].targetRPM, 6000)
        try m.setAllAuto()
        XCTAssertFalse(try m.listFans()[0].isManual)
    }
}
