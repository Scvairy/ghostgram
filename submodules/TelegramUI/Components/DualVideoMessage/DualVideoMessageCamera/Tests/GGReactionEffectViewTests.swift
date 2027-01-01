import UIKit
import XCTest
@testable import DualVideoMessageCamera

/// An effect lasts as long as it was made to, however slowly its frames are drawn.
final class GGReactionEffectViewTests: XCTestCase {
    private final class Frames: GGReactionEffectFrames {
        let frameCount = 30
        let frameRate = 60.0
        let drawingTime: Double
        var drawn: [Int] = []

        init(drawingTime: Double) {
            self.drawingTime = drawingTime
        }

        func image(at index: Int, pixels: Int) -> CGImage? {
            self.drawn.append(index)
            Thread.sleep(forTimeInterval: self.drawingTime)
            let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            return context?.makeImage()
        }
    }

    /// Plays half a second of effect, ticked 60 times a second of real time (a test process has no screen: a display
    /// link never fires there, and a window without a scene is no place for a view). Returns how long it lasted.
    private func play(drawingTime: Double) -> (duration: Double, frames: Frames, shown: Int) {
        let frames = Frames(drawingTime: drawingTime)
        let queue = DispatchQueue(label: "test.effects")
        var isFinished = false
        let view = GGReactionEffectView(pixels: 16, queue: queue, makeFrames: { frames }, onFinished: { _ in isFinished = true })
        let container = UIView()
        container.addSubview(view)
        // (The frames are made on the queue and handed over on the main one.)
        queue.sync {}
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let started = CACurrentMediaTime()
        while !isFinished, CACurrentMediaTime() - started < 5.0 {
            view.tick(now: CACurrentMediaTime())
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 60.0))
        }
        let duration = CACurrentMediaTime() - started
        queue.sync {}
        XCTAssertTrue(isFinished)
        XCTAssertNil(view.superview)
        return (duration, frames, view.shownFrames)
    }

    /// 50 ms a frame, three times too slow: drawn one after another they would take 1.5 s.
    func testSlowDrawingDropsFramesAndKeepsTime() {
        let result = self.play(drawingTime: 0.05)
        XCTAssertGreaterThan(result.duration, 0.45)
        XCTAssertLessThan(result.duration, 1.0)
        XCTAssertGreaterThan(result.shown, 2)
        XCTAssertLessThan(result.frames.drawn.count, 15)
        XCTAssertEqual(result.frames.drawn, result.frames.drawn.sorted())
    }

    func testFastDrawingKeepsTheSameTime() {
        let result = self.play(drawingTime: 0.0)
        XCTAssertGreaterThan(result.duration, 0.45)
        XCTAssertLessThan(result.duration, 1.0)
    }

    func testFrameFollowsTheClock() {
        XCTAssertEqual(GGReactionEffectView.frame(at: 0.0, frameRate: 60.0, frameCount: 180), 0)
        XCTAssertEqual(GGReactionEffectView.frame(at: 1.0, frameRate: 60.0, frameCount: 180), 60)
        XCTAssertEqual(GGReactionEffectView.frame(at: 2.99, frameRate: 60.0, frameCount: 180), 179)
        XCTAssertNil(GGReactionEffectView.frame(at: 3.0, frameRate: 60.0, frameCount: 180))
    }

    func testPixelsAreCappedAndUnpadded() {
        XCTAssertEqual(GGReactionEffectView.pixels(side: 710.0, screenScale: 3.0), 1280)
        XCTAssertEqual(GGReactionEffectView.pixels(side: 105.0, screenScale: 3.0), 304)
    }

    func testMissingEffectIsGivenUp() {
        let finished = self.expectation(description: "finished")
        let view = GGReactionEffectView(pixels: 16, makeFrames: { nil }, onFinished: { _ in finished.fulfill() })
        let container = UIView()
        container.addSubview(view)
        self.wait(for: [finished], timeout: 5.0)
        XCTAssertNil(view.superview)
    }
}
