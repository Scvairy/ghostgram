import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import TelegramCore

// GHOST: a dual round video (video messages v2) in a notification. Its file holds both cameras side by side on white, and
// the server's thumbnail is of that whole frame: attached as it is, it shows one small picture with white around it.

/// The square of the camera in the big circle at the start, as a unit rect of the frame (y down); nil for a round
/// video of one picture and for any other file.
func ggDualRoundVideoStartRect(of file: TelegramMediaFile) -> CGRect? {
    for attribute in file.attributes {
        guard case let .Video(_, size, flags, _, _, _, displayMetadata) = attribute, flags.contains(.instantRoundVideo), let displayMetadata else {
            continue
        }
        var tracks: (primary: TelegramMediaVideoDisplayMetadata.Rect, secondary: TelegramMediaVideoDisplayMetadata.Rect?)?
        var swapped = false
        for event in displayMetadata.events where event.pts == 0 {
            switch event.data {
            case let .trackMap(primary, secondary):
                if tracks == nil {
                    tracks = (primary, secondary)
                }
            case let .layout(isSwapped, _):
                swapped = isSwapped
            default:
                break
            }
        }
        guard let tracks, size.width > 0, size.height > 0 else {
            return nil
        }
        // Rects are in tenths of a pixel.
        let rect = swapped ? (tracks.secondary ?? tracks.primary) : tracks.primary
        let width = CGFloat(size.width) * 10.0
        let height = CGFloat(size.height) * 10.0
        let unit = CGRect(x: CGFloat(rect.x) / width, y: CGFloat(rect.y) / height, width: CGFloat(rect.w) / width, height: CGFloat(rect.h) / height).intersection(CGRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0))
        return unit.isNull || unit.width <= 0.0 || unit.height <= 0.0 ? nil : unit
    }
    return nil
}

/// `image` (the file's whole frame) cut to `rect`, a unit rect.
func ggDualRoundVideoCut(_ image: CGImage, to rect: CGRect) -> CGImage? {
    let width = CGFloat(image.width)
    let height = CGFloat(image.height)
    return image.cropping(to: CGRect(x: rect.minX * width, y: rect.minY * height, width: rect.width * width, height: rect.height * height).insetBy(dx: 0.5, dy: 0.5).integral)
}

/// A copy of the thumbnail at `path` with the start's camera alone; nil when there is nothing to cut.
func ggDualRoundVideoThumbnail(file: TelegramMediaFile, path: String) -> String? {
    guard let rect = ggDualRoundVideoStartRect(of: file), let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil), let cut = ggDualRoundVideoCut(image, to: rect) else {
        return nil
    }
    let target = EngineTempBox.shared.tempFile(fileName: "image.jpg").path
    guard let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: target) as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
        return nil
    }
    CGImageDestinationAddImage(destination, cut, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    return CGImageDestinationFinalize(destination) ? target : nil
}
