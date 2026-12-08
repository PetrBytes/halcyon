import AppKit
import UniformTypeIdentifiers
import XCTest
@testable import HUDKit

final class HUDGeometryTests: XCTestCase {
    let area = CGRect(x: 12, y: 12, width: 1000, height: 600)

    func testCornersStayFlushWithTheEdges() {
        let size = CGSize(width: 200, height: 100)
        XCTAssertEqual(HUDGeometry.frame(for: .topLeft, size: size, in: area).origin, CGPoint(x: 12, y: 512))
        XCTAssertEqual(HUDGeometry.frame(for: .topRight, size: size, in: area).origin, CGPoint(x: 812, y: 512))
        XCTAssertEqual(HUDGeometry.frame(for: .bottomLeft, size: size, in: area).origin, CGPoint(x: 12, y: 12))
        // A taller widget at the top keeps its top edge where it was.
        XCTAssertEqual(HUDGeometry.frame(for: .topRight, size: CGSize(width: 200, height: 300), in: area).maxY, area.maxY)
    }

    func testPositionRoundTrips() {
        let frame = CGRect(x: 400, y: 200, width: 200, height: 100)
        let p = HUDGeometry.position(for: frame, in: area)
        XCTAssertEqual(HUDGeometry.frame(for: p, size: frame.size, in: area), frame)
    }

    func testFadeEasesFromFloorToOne() {
        XCTAssertEqual(HUDGeometry.fadeFactor(distance: 0, near: 2, far: 110, floor: 0.05), 0.05, accuracy: 1e-9)
        XCTAssertEqual(HUDGeometry.fadeFactor(distance: 500, near: 2, far: 110, floor: 0.05), 1, accuracy: 1e-9)
        let mid = HUDGeometry.fadeFactor(distance: 56, near: 2, far: 110, floor: 0.05)
        XCTAssert(mid > 0.05 && mid < 1)
        XCTAssertEqual(HUDGeometry.distance(from: CGPoint(x: 5, y: 5), to: CGRect(x: 0, y: 0, width: 10, height: 10)), 0)
        XCTAssertEqual(HUDGeometry.distance(from: CGPoint(x: 13, y: 14), to: CGRect(x: 0, y: 0, width: 10, height: 10)), 5)
    }

    func testSnapsToEdgesAndNeighbours() {
        let bounds = area.insetBy(dx: -12, dy: -12)
        let nearLeft = CGRect(x: 18, y: 300, width: 200, height: 100)
        XCTAssertEqual(HUDGeometry.snap(nearLeft, area: area, bounds: bounds, others: []).minX, area.minX)
        let neighbour = CGRect(x: 400, y: 300, width: 200, height: 100)
        let beside = CGRect(x: 615, y: 305, width: 200, height: 100)
        let snapped = HUDGeometry.snap(beside, area: area, bounds: bounds, others: [neighbour])
        XCTAssertEqual(snapped.minX, neighbour.maxX + HUDGeometry.margin)
        XCTAssertEqual(snapped.minY, neighbour.minY)
        let offscreen = CGRect(x: -400, y: 300, width: 200, height: 100)
        XCTAssertEqual(HUDGeometry.snap(offscreen, area: area, bounds: bounds, others: []).minX, bounds.minX)
    }

    func testDefaultSpotsMoveClearOfOtherWidgets() {
        let system = HUDGeometry.frame(for: .topRight, size: CGSize(width: 200, height: 191), in: area)
        let fans = HUDGeometry.frame(for: HUDPosition(x: 1, y: 0.2), size: CGSize(width: 200, height: 124), in: area)
        XCTAssert(fans.intersects(system))
        let moved = HUDGeometry.clear(fans, of: [system], in: area, downward: true)
        XCTAssertEqual(moved.maxY, system.minY - HUDGeometry.margin)
        XCTAssertEqual(moved.minX, fans.minX)
        // Moving up from the bottom edge works the same way.
        let low = CGRect(x: fans.minX, y: area.minY, width: 200, height: 100)
        let above = HUDGeometry.clear(CGRect(x: fans.minX, y: 60, width: 200, height: 80), of: [low],
                                      in: area, downward: false)
        XCTAssertEqual(above.minY, low.maxY + HUDGeometry.margin)
        // Already clear, or no room to move: unchanged.
        let left = HUDGeometry.frame(for: .topLeft, size: system.size, in: area)
        XCTAssertEqual(HUDGeometry.clear(fans, of: [left], in: area, downward: true), fans)
        let column = CGRect(x: fans.minX, y: area.minY, width: 200, height: area.height)
        XCTAssertEqual(HUDGeometry.clear(fans, of: [column], in: area, downward: true), fans)
    }

    func testSettingsKeepDefaultsForNewKeys() throws {
        var settings = HUDSettings()
        settings.opacity = 0.5
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
        saved.removeValue(forKey: "fadeDistance")   // as if saved by an older version
        let data = try JSONSerialization.data(withJSONObject: saved)
        let loaded = try XCTUnwrap(decodeMerged(data, over: HUDSettings()))
        XCTAssertEqual(loaded.opacity, 0.5)
        XCTAssertEqual(loaded.fadeDistance, HUDSettings().fadeDistance)
    }
}

final class IconBitmapTests: XCTestCase {
    func testIconsBecomeSmallBitmapsAtTwiceTheSize() throws {
        let icon = NSWorkspace.shared.icon(for: .applicationBundle)
        let bitmap = icon.bitmap(points: 16)
        XCTAssertEqual(bitmap.size, NSSize(width: 16, height: 16))
        XCTAssertEqual(bitmap.representations.count, 1)
        let rep = try XCTUnwrap(bitmap.representations.first as? NSBitmapImageRep)
        XCTAssertEqual(rep.pixelsWide, 32)
        XCTAssertEqual(rep.pixelsHigh, 32)
        // The icon was drawn into it: the middle isn't transparent.
        XCTAssertGreaterThan(rep.colorAt(x: 16, y: 16)?.alphaComponent ?? 0, 0.5)
    }
}

final class HUDScaleTests: XCTestCase {
    func testRoundsUpToOneTwoOrFive() {
        XCTAssertEqual(HUDScale.nice(437_000), 500_000)
        XCTAssertEqual(HUDScale.nice(1_000_000), 1_000_000)
        XCTAssertEqual(HUDScale.nice(1_200_000), 2_000_000)
        XCTAssertEqual(HUDScale.nice(13), 20)
        XCTAssertEqual(HUDScale.nice(0, floor: 10), 10)
    }
}
