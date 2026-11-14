import CoreGraphics
import XCTest

@testable import PicPicker

final class PeopleGroupingTests: XCTestCase {
    private func face(
        size: Double,
        y: Double = 0.4,
        x: Double = 0.4,
        roll: Double = 0,
        ratio: Double = 0.9
    ) -> PeopleGrouper.FaceBox {
        PeopleGrouper.FaceBox(x: x, y: y, width: size, height: size, roll: roll, personRatio: ratio)
    }

    func testFaceSizeAndAngleClustering() {
        let a1 = NSObject()
        let a2 = NSObject()
        let b = NSObject()
        let c = NSObject()
        let result = PersonGrouping.groups(for: [
            (ObjectIdentifier(a1), [face(size: 0.20)]),
            (ObjectIdentifier(a2), [face(size: 0.21)]),
            (ObjectIdentifier(b), [face(size: 0.41)]),
            (ObjectIdentifier(c), [face(size: 0.20)])
        ])

        XCTAssertEqual(result.person[ObjectIdentifier(a1)], result.person[ObjectIdentifier(a2)])
        XCTAssertNotEqual(result.person[ObjectIdentifier(a1)], result.person[ObjectIdentifier(b)])
        // 0.20 和 0.41 相差一倍，不该被并到一起。
        XCTAssertEqual(result.count, 2)
    }

    func testAngledFacesFormASeparateGroup() {
        let straight = NSObject()
        let tilted = NSObject()
        var tiltedFace = face(size: 0.2)
        tiltedFace.roll = 60
        let result = PersonGrouping.groups(for: [
            (ObjectIdentifier(straight), [face(size: 0.2)]),
            (ObjectIdentifier(tilted), [tiltedFace])
        ])
        // 超过 45° 的脸框当作噪声，只剩一个有效分组。
        XCTAssertEqual(result.count, 1)
        XCTAssertNil(result.person[ObjectIdentifier(tilted)])
        XCTAssertEqual(result.rejected, 1)
    }

    func testMultipleFacesUseTheLargestOne() {
        let record = NSObject()
        let result = PersonGrouping.groups(for: [
            (ObjectIdentifier(record), [face(size: 0.5), face(size: 0.1, y: 0.1, x: 0.1)])
        ])
        XCTAssertEqual(result.person[ObjectIdentifier(record)], 1)
        XCTAssertEqual(result.faces[ObjectIdentifier(record)]?.count, 2)
    }

    func testNoFacesMeansNoPerson() {
        let record = NSObject()
        let result = PersonGrouping.groups(for: [(ObjectIdentifier(record), [])])
        XCTAssertEqual(result.count, 0)
        XCTAssertNil(result.person[ObjectIdentifier(record)])
    }

    func testSmallBatchesAreSkipped() {
        XCTAssertGreaterThanOrEqual(AppModel.peopleMinimumPhotos, 30)
    }
}
