import XCTest
@testable import VideoMessageCameraScreen

// GHOST: a camera that stops on a flip ends the segment instead of looking as if it were still recording
final class GGRoundVideoStallDetectorTests: XCTestCase {
    func testRunningRecordingAndCameraFlipAreNotStalls() {
        var detector = GGRoundVideoStallDetector()
        for i in 1 ... 100 {
            XCTAssertFalse(detector.update(duration: Double(i) * 0.09))
        }
        // A flip: about a second without frames, then the recording goes on.
        for _ in 0 ..< 12 {
            XCTAssertFalse(detector.update(duration: 9.0))
        }
        for i in 1 ... 40 {
            XCTAssertFalse(detector.update(duration: 9.0 + Double(i) * 0.09))
        }
    }

    func testStallIsReportedOnce() {
        var detector = GGRoundVideoStallDetector()
        XCTAssertFalse(detector.update(duration: 2.0))
        var reports: [Int] = []
        for i in 1 ... 200 where detector.update(duration: 2.0) {
            reports.append(i)
        }
        XCTAssertEqual(reports, [GGRoundVideoStallDetector.reportCount])
    }

    func testWaitingForTheFirstFrameIsNotAStall() {
        var detector = GGRoundVideoStallDetector()
        for _ in 0 ..< 200 {
            XCTAssertFalse(detector.update(duration: 0.0))
        }
    }
}
