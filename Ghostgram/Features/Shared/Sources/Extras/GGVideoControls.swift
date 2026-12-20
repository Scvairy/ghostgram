import Foundation

/// One press. Keep the horizontal selection stable during the downward stroke.
public struct GGVideoSpeedHold {
    public let initialRate: Double
    public private(set) var currentRate: Double
    public private(set) var progress: CGFloat = 0
    public var locked: Bool { progress == 1 }

    public init(rate: Double) {
        initialRate = rate
        currentRate = min(4, rate + 1)
    }

    public mutating func move(horizontal: CGFloat, down: CGFloat) {
        guard !locked else { return }
        progress = min(1, max(0, (down - 12) / 52))
        guard progress == 0 else { return }
        // Telegram's original horizontal interpolation, including the 4x ceiling.
        let fraction = min(1, abs(Double(horizontal)) / 100)
        currentRate = max(1, min(4, (initialRate + 1) * (1 - fraction) + (horizontal < 0 ? 1 : 3) * fraction))
    }
}

/// Fit the scrubber between the actual glass groups. Leave room for two long timestamps,
/// the optional play button and a usable seek target even on narrow displays.
public func ggVideoTimeline(panel: CGRect, left: CGFloat, right: CGFloat) -> CGRect? {
    let start = panel.minX + (left > 0 ? left + 10 : 0)
    let end = panel.maxX - (right > 0 ? right + 10 : 0)
    guard end - start >= 288 else { return nil }
    return CGRect(x: start, y: panel.minY, width: end - start, height: panel.height)
}
