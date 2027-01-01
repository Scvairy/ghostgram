import CoreGraphics
import Foundation
import XCTest
import TelegramCore
@testable import NotificationServiceExtensionLib

// GHOST: a dual round video's notification shows the start's camera alone, not the whole frame on white.
final class GGDualRoundVideoThumbnailTests: XCTestCase {
    private typealias Metadata = TelegramMediaVideoDisplayMetadata
    private let main = Metadata.Rect(x: 480, y: 480, w: 4800, h: 4800)
    private let small = Metadata.Rect(x: 5990, y: 230, w: 2260, h: 2260)

    private func file(_ events: [Metadata.Event]?) -> TelegramMediaFile {
        let preview = TelegramMediaImageRepresentation(dimensions: PixelDimensions(width: 320, height: 320), resource: LocalFileMediaResource(fileId: 1), progressiveSizes: [], immediateThumbnailData: nil)
        return TelegramMediaFile(fileId: EngineMedia.Id(namespace: Namespaces.Media.CloudFile, id: 1), partialReference: nil, resource: LocalFileMediaResource(fileId: 2), previewRepresentations: [preview], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "video/mp4", size: nil, attributes: [.Video(duration: 1.0, size: PixelDimensions(width: 848, height: 848), flags: [.instantRoundVideo], preloadSize: nil, coverTime: nil, videoCodec: nil, displayMetadata: events.map(Metadata.init(events:)))], alternativeRepresentations: [])
    }

    func testTheStartsCameraIsCut() throws {
        let map = Metadata.Event(pts: 0, isInstant: true, data: .trackMap(primary: self.main, secondary: self.small))
        let rect = try XCTUnwrap(ggDualRoundVideoStartRect(of: self.file([map])))
        XCTAssertEqual(rect.minX, 48.0 / 848.0, accuracy: 0.0001)
        XCTAssertEqual(rect.width, 480.0 / 848.0, accuracy: 0.0001)
        let swapped = try XCTUnwrap(ggDualRoundVideoStartRect(of: self.file([map, Metadata.Event(pts: 0, isInstant: true, data: .layout(swapped: true, pip: true))])))
        XCTAssertEqual(swapped.minX, 599.0 / 848.0, accuracy: 0.0001)
        // A change later in the message is not its start.
        XCTAssertEqual(rect, ggDualRoundVideoStartRect(of: self.file([map, Metadata.Event(pts: 600, isInstant: true, data: .layout(swapped: true, pip: true))])))
    }

    func testAPlainRoundVideoIsLeftAlone() {
        XCTAssertNil(ggDualRoundVideoStartRect(of: self.file(nil)))
        XCTAssertNil(ggDualRoundVideoThumbnail(file: self.file(nil), path: "/nowhere"))
    }

    func testTheCutHasNoWhite() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 320, height: 320, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 320))
        context.setFillColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
        let side = 576.0 / 848.0 * 320.0
        context.fill(CGRect(x: 0.0, y: 320.0 - side, width: side, height: side))
        let map = Metadata.Event(pts: 0, isInstant: true, data: .trackMap(primary: self.main, secondary: nil))
        let rect = try XCTUnwrap(ggDualRoundVideoStartRect(of: self.file([map])))
        let cut = try XCTUnwrap(ggDualRoundVideoCut(try XCTUnwrap(context.makeImage()), to: rect))
        XCTAssertEqual(cut.width, cut.height)
        let data = try XCTUnwrap(cut.dataProvider?.data as Data?)
        for y in 0 ..< cut.height {
            for x in 0 ..< cut.width {
                XCTAssertLessThan(data[data.startIndex + y * cut.bytesPerRow + x * 4], 10)
            }
        }
    }
}
