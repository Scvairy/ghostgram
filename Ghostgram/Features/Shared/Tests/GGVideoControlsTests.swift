import Foundation
import XCTest

final class GGVideoControlsTests: XCTestCase {
    func testHorizontalThenDown() {
        var hold = GGVideoSpeedHold(rate: 1)
        XCTAssertEqual(hold.currentRate, 2)
        hold.move(horizontal: -40, down: 4)
        XCTAssertEqual(hold.currentRate, 1.6, accuracy: 0.001)
        hold.move(horizontal: -30, down: 38)
        XCTAssertEqual(hold.progress, 0.5)
        XCTAssertFalse(hold.locked)
        hold.move(horizontal: 20, down: 64)
        XCTAssertTrue(hold.locked)
        hold.move(horizontal: 90, down: 0)
        XCTAssertEqual(hold.currentRate, 1.6, accuracy: 0.001)
    }

    func testBackOutAndReadjust() {
        var hold = GGVideoSpeedHold(rate: 1.5)
        hold.move(horizontal: 0, down: 63)
        XCTAssertFalse(hold.locked)
        hold.move(horizontal: 50, down: 0)
        XCTAssertEqual(hold.currentRate, 2.75)
        XCTAssertEqual(hold.initialRate, 1.5)
        XCTAssertEqual(hold.progress, 0)
    }

    func testLandscapeGroups() throws {
        for width in [568, 667, 812, 956] {
            let panel = CGRect(x: 26, y: 2, width: width - 52, height: 44)
            let bar = try XCTUnwrap(ggVideoTimeline(panel: panel, left: 44, right: 132))
            XCTAssertEqual(bar.minX, panel.minX + 54)
            XCTAssertEqual(bar.maxX, panel.maxX - 142)
            XCTAssertEqual(bar.midY, panel.midY)
        }
        XCTAssertNil(ggVideoTimeline(panel: CGRect(x: 0, y: 0, width: 420, height: 44), left: 44, right: 132))
    }
}
