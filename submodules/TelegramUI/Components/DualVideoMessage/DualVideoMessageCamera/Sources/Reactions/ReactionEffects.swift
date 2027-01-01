import Foundation
import QuartzCore
import UIKit
import Display
import DualRoundVideoModel

/// Telegram's emoji effects played over everything, like a premium sticker's effect: the burst starts at the hand and
/// flies out past the circle, towards the middle of the screen. The app's own `.tgs` (`DualVideoReaction_<kind>`, in
/// the app bundle), played by tlottie through `GGReactionEffectView`.
enum ReactionEffects {
    /// The effect's side, in circle diameters.
    static let scale: CGFloat = 1.6
    /// How far from the circle's centre a burst may start (in diameters): it always starts on the picture.
    private static let reach: CGFloat = 0.34

    static func resourceName(for kind: DualRoundVideoReaction.Kind) -> String {
        return "DualVideoReaction_" + kind.rawValue
    }

    /// Plays `kind` once in `container`, bursting from `position` (in the circle's square, 0…1, y down) of `circle`
    /// (container coordinates) and spreading towards `spreadTowardsX`, `scale` circle diameters big. Gone from the
    /// container once played.
    @discardableResult
    static func play(_ kind: DualRoundVideoReaction.Kind, in container: UIView, circle: CGRect, from position: CGPoint, spreadTowardsX: CGFloat, scale: CGFloat = ReactionEffects.scale, log: ((String) -> Void)? = nil) -> UIView? {
        guard circle.width > 1.0 else {
            return nil
        }
        var offset = CGPoint(x: position.x - 0.5, y: position.y - 0.5)
        let length = hypot(offset.x, offset.y)
        if length > self.reach {
            offset = CGPoint(x: offset.x * self.reach / length, y: offset.y * self.reach / length)
        }
        let start = CGPoint(x: circle.midX + offset.x * circle.width, y: circle.midY + offset.y * circle.height)
        // As drawn, the burst flies to the left; mirrored when the middle of the screen is to the right.
        let mirrored = start.x < spreadTowardsX
        let side = circle.width * scale
        let emitter = kind.emitter

        // GHOST: played by the clock, not by `AnimatedStickerNode`, which played it in slow motion (see the view).
        let name = self.resourceName(for: kind)
        let view = GGReactionEffectView(pixels: GGReactionEffectView.pixels(side: side, screenScale: UIScreenScale), makeFrames: {
            return GGReactionEffectLottieFrames(resourceName: name)
        }, onFinished: { summary in
            log?("effect \(kind.rawValue): \(summary)")
        })
        view.bounds = CGRect(x: 0.0, y: 0.0, width: side, height: side)
        view.center = CGPoint(x: start.x - (emitter.x - 0.5) * side * (mirrored ? -1.0 : 1.0), y: start.y - (emitter.y - 0.5) * side)
        if mirrored {
            view.transform = CGAffineTransform(scaleX: -1.0, y: 1.0)
        }
        container.addSubview(view)
        return view
    }
}

/// Plays a message's reactions whenever its playback passes them (every loop).
final class ReactionReplay {
    private let reactions: [DualRoundVideoReaction]
    private let time: () -> Double?
    private let play: (DualRoundVideoReaction) -> Void
    private var link: CADisplayLink?
    private var lastTime: Double?
    /// The part of the message that plays, when trimmed: coming round starts at its beginning.
    var range: ClosedRange<Double>?

    /// - Parameters:
    ///   - time: seconds into the message now (nil once the player is gone).
    ///   - play: shows a reaction whose moment has just come.
    init(reactions: [DualRoundVideoReaction], time: @escaping () -> Double?, play: @escaping (DualRoundVideoReaction) -> Void) {
        self.reactions = reactions.sorted(by: { $0.time < $1.time })
        self.time = time
        self.play = play
        guard !reactions.isEmpty else {
            return
        }
        let link = CADisplayLink(target: ReactionReplayTarget(self), selector: #selector(ReactionReplayTarget.tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    deinit {
        self.link?.invalidate()
    }

    func stop() {
        self.link?.invalidate()
        self.link = nil
    }

    fileprivate func tick() {
        guard let now = self.time() else {
            self.stop()
            return
        }
        // No time now (the item is still loading, or a finger is scrubbing): pick up from wherever it is next.
        guard now.isFinite else {
            self.lastTime = nil
            return
        }
        defer {
            self.lastTime = now
        }
        guard let last = self.lastTime, now != last else {
            return
        }
        if now > last {
            // Playing on (a jump forward is a seek: nothing to replay).
            guard now - last < 0.5 else {
                return
            }
            for reaction in self.reactions where reaction.time > last && reaction.time <= now {
                self.play(reaction)
            }
        } else {
            // Looped back to the start.
            let start = self.range?.lowerBound ?? 0.0
            for reaction in self.reactions where reaction.time >= start && reaction.time <= now {
                self.play(reaction)
            }
        }
    }
}

private final class ReactionReplayTarget {
    weak var replay: ReactionReplay?

    init(_ replay: ReactionReplay) {
        self.replay = replay
    }

    @objc func tick(_ link: CADisplayLink) {
        if let replay = self.replay {
            replay.tick()
        } else {
            link.invalidate()
        }
    }
}
