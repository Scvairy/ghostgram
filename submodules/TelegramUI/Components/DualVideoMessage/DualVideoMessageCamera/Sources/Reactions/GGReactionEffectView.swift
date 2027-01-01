import AppBundle
import Display
import Foundation
import GZip
import LottieBinding
import UIKit

/// The frames of an effect. Made and drawn on the player's queue only.
protocol GGReactionEffectFrames: AnyObject {
    var frameCount: Int { get }
    var frameRate: Double { get }
    func image(at index: Int, pixels: Int) -> CGImage?
}

/// A `.tgs` of the app bundle.
final class GGReactionEffectLottieFrames: GGReactionEffectFrames {
    private let animation: LottieInstance

    init?(resourceName: String) {
        guard let path = getAppBundle().path(forResource: resourceName, ofType: "tgs"), let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return nil
        }
        guard let animation = makeLottieInstance(data: TGGUnzipData(data, 8 * 1024 * 1024) ?? data, fitzModifier: .none, colorReplacements: nil) else {
            return nil
        }
        self.animation = animation
    }

    var frameCount: Int {
        return max(1, Int(self.animation.frameCount))
    }

    var frameRate: Double {
        return Double(max(1, self.animation.frameRate))
    }

    func image(at index: Int, pixels: Int) -> CGImage? {
        let size = CGSize(width: CGFloat(pixels), height: CGFloat(pixels))
        return generateImagePixel(size, scale: 1.0, pixelGenerator: { _, bytes, bytesPerRow in
            memset(bytes, 0, bytesPerRow * pixels)
            self.animation.renderFrame(with: Int32(index), into: bytes, width: Int32(pixels), height: Int32(pixels), bytesPerRow: Int32(bytesPerRow))
        })?.cgImage
    }
}

/// Plays an effect once by the clock: each time it draws the frame due now, and the ones it had no time for are left
/// out. (`AnimatedStickerNode` draws every frame in turn, one a timer's tick, so when a frame takes longer than its
/// sixtieth of a second, as with two cameras running, the whole effect plays in slow motion.)
final class GGReactionEffectView: UIView {
    /// More than this is not drawn: an effect is over a full-width circle 2100 pixels wide on a big phone, and its
    /// frames are drawn on the CPU and copied to the render server.
    static let maximumPixels = 1280

    /// One queue for all effects, and not the stickers' one: several at once take turns, a core at most.
    private static let sharedQueue = DispatchQueue(label: "gg.reaction-effects", qos: .userInitiated)

    /// Rows of a multiple of 16 pixels have no padding: tlottie draws straight into them.
    static func pixels(side: CGFloat, screenScale: CGFloat) -> Int {
        return max(16, min(self.maximumPixels, Int(side * screenScale)) / 16 * 16)
    }

    /// The frame due `elapsed` seconds after the start; nil once the effect is over.
    static func frame(at elapsed: Double, frameRate: Double, frameCount: Int) -> Int? {
        let index = Int((max(0.0, elapsed) * frameRate + 0.001).rounded(.down))
        return index < frameCount ? index : nil
    }

    private let pixels: Int
    private let queue: DispatchQueue
    private let onFinished: (String) -> Void

    private var frames: GGReactionEffectFrames?
    private var frameCount = 0
    private var frameRate = 60.0
    private var startTime: Double?
    private var isDrawing = false
    private var isFinished = false
    private var lastIndex: Int?
    private var link: CADisplayLink?

    private(set) var shownFrames = 0
    private var drawingTime = 0.0
    private var longestDrawing = 0.0

    /// - Parameters:
    ///   - makeFrames: called on the queue.
    ///   - onFinished: once played or given up (main queue), with a line for the log. The view has left its superview.
    init(pixels: Int, queue: DispatchQueue = GGReactionEffectView.sharedQueue, makeFrames: @escaping () -> GGReactionEffectFrames?, onFinished: @escaping (String) -> Void) {
        self.pixels = pixels
        self.queue = queue
        self.onFinished = onFinished

        super.init(frame: CGRect())

        self.isUserInteractionEnabled = false
        queue.async { [weak self] in
            let frames = makeFrames()
            let frameCount = frames?.frameCount ?? 0
            let frameRate = frames?.frameRate ?? 60.0
            DispatchQueue.main.async {
                guard let self, !self.isFinished else {
                    return
                }
                guard let frames else {
                    self.finish("not loaded")
                    return
                }
                self.frames = frames
                self.frameCount = frameCount
                self.frameRate = frameRate
                self.updateLink()
            }
        }
    }

    required init?(coder: NSCoder) {
        preconditionFailure()
    }

    deinit {
        self.link?.invalidate()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        self.updateLink()
    }

    private func updateLink() {
        guard self.window != nil, self.frames != nil, !self.isFinished else {
            self.link?.invalidate()
            self.link = nil
            return
        }
        guard self.link == nil else {
            return
        }
        let link = CADisplayLink(target: GGReactionEffectLinkTarget(self), selector: #selector(GGReactionEffectLinkTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30.0, maximum: 60.0, preferred: 60.0)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// `now`: seconds of any steady clock. The first one starts the effect.
    func tick(now: Double) {
        guard let frames = self.frames, !self.isFinished else {
            return
        }
        let startTime = self.startTime ?? now
        self.startTime = startTime
        let elapsed = now - startTime
        guard let index = Self.frame(at: elapsed, frameRate: self.frameRate, frameCount: self.frameCount) else {
            let drawn = max(1, self.shownFrames)
            self.finish(String(format: "%.2f s of %.2f, %d frames of %d shown (%.0f fps), drawing avg %.1f ms, max %.1f ms, %d px", elapsed, Double(self.frameCount) / self.frameRate, self.shownFrames, self.frameCount, Double(self.shownFrames) / max(elapsed, 0.001), self.drawingTime / Double(drawn) * 1000.0, self.longestDrawing * 1000.0, self.pixels))
            return
        }
        guard !self.isDrawing, index != self.lastIndex else {
            return
        }
        self.isDrawing = true
        self.lastIndex = index
        let pixels = self.pixels
        self.queue.async { [weak self] in
            let started = CACurrentMediaTime()
            let image = autoreleasepool {
                return frames.image(at: index, pixels: pixels)
            }
            let duration = CACurrentMediaTime() - started
            DispatchQueue.main.async {
                guard let self else {
                    return
                }
                self.isDrawing = false
                guard !self.isFinished, let image else {
                    return
                }
                self.shownFrames += 1
                self.drawingTime += duration
                self.longestDrawing = max(self.longestDrawing, duration)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.layer.contents = image
                CATransaction.commit()
            }
        }
    }

    private func finish(_ summary: String) {
        self.isFinished = true
        self.link?.invalidate()
        self.link = nil
        self.removeFromSuperview()
        self.onFinished(summary)
    }
}

private final class GGReactionEffectLinkTarget {
    private weak var view: GGReactionEffectView?

    init(_ view: GGReactionEffectView) {
        self.view = view
    }

    @objc func tick(_ link: CADisplayLink) {
        if let view = self.view {
            view.tick(now: link.timestamp)
        } else {
            link.invalidate()
        }
    }
}
