// The «read» button of a chat whose reads are held (GGReopenReadHold): it stands on top of the chat's
// round buttons once unread messages are on screen and the Unread Messages bar is above it, and does what
// a tap on the bar does.
import Foundation
import UIKit
import AsyncDisplayKit
import Display
import ChatMessageItemImpl
import ChatMessageItemView
import Postbox
import TelegramCore
import GGCore

extension ChatHistoryNavigationButtonNode {
    /// GHOST hook target: ChatHistoryNavigationButtonNode, the image of the `.ggRead` type.
    static func ggReadImage() -> UIImage? {
        return generateImage(CGSize(width: 38.0, height: 38.0), contextGenerator: { size, context in
            context.clear(CGRect(origin: CGPoint(), size: size))
            if let image = generateTintedImage(image: UIImage(bundleImageName: "Chat/GGReadChat"), color: UIColor.white), let cgImage = image.cgImage {
                context.draw(cgImage, in: CGRect(origin: CGPoint(x: floor((size.width - image.size.width) / 2.0), y: floor((size.height - image.size.height) / 2.0)), size: image.size))
            }
        })?.withRenderingMode(.alwaysTemplate)
    }
}

extension ChatHistoryNavigationButtons {
    /// GHOST hook target: the end of ChatHistoryNavigationButtons.updateLayout. `offset` is the height of the buttons
    /// already in the column: the read button goes past them, so they never move for it.
    func ggLayoutReadButton(offset: CGFloat, buttonSize: CGSize, completeSize: CGSize, isChatRotated: Bool, transition: ContainedViewLayoutTransition) {
        let button = self.ggReadButton
        if self.ggShowsReadButton {
            button.isHidden = false
            transition.updateAlpha(node: button, alpha: 1.0)
            transition.updateTransformScale(node: button, scale: 1.0)
        } else {
            transition.updateAlpha(node: button, alpha: 0.0, completion: { [weak self] completed in
                guard let self, completed, !self.ggShowsReadButton else {
                    return
                }
                self.ggReadButton.isHidden = true
            })
            transition.updateTransformScale(node: button, scale: 0.2)
        }
        let y = isChatRotated ? completeSize.height - buttonSize.height - offset : offset
        transition.updatePosition(node: button, position: CGRect(origin: CGPoint(x: 0.0, y: y), size: buttonSize).center)
    }
}

/// Decides when the read button shows. The unread counter and the bar change one after the other, so the
/// button waits for both before it appears; it hides at once.
final class GGReadButtonVisibility {
    private static let appearanceDelay: Double = 0.2

    private var pending: DispatchWorkItem?

    func update(chat: ChatControllerImpl, hasHeldUnread: Bool, perform: @escaping () -> Void) {
        let buttons = chat.chatDisplayNode.navigateButtons
        guard hasHeldUnread, GGReadButtonVisibility.isUnreadBarOffScreen(chat.chatDisplayNode.historyNode) else {
            self.cancel()
            buttons.ggShowsReadButton = false
            return
        }
        guard !buttons.ggShowsReadButton, self.pending == nil else {
            return
        }
        let work = DispatchWorkItem { [weak self, weak buttons] in
            self?.pending = nil
            buttons?.ggReadButton.tapped = perform
            buttons?.ggShowsReadButton = true
        }
        self.pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + GGReadButtonVisibility.appearanceDelay, execute: work)
    }

    func cancel() {
        self.pending?.cancel()
        self.pending = nil
    }

    static func messagesOnScreen(_ historyNode: ChatHistoryListNodeImpl) -> [Message] {
        let visibleMinY = historyNode.insets.top
        let visibleMaxY = historyNode.bounds.height - historyNode.insets.bottom
        var result: [Message] = []
        historyNode.forEachVisibleItemNode { itemNode in
            if let itemNode = itemNode as? ChatMessageItemView, let item = itemNode.item, let frame = historyNode.itemNodeFrame(itemNode), frame.maxY > visibleMinY, frame.minY < visibleMaxY {
                result.append(contentsOf: item.content.map({ $0.0 }))
            }
        }
        return result
    }

    private static func isUnreadBarOffScreen(_ historyNode: ChatHistoryListNodeImpl) -> Bool {
        // List space: the list is rotated, so the top inset is the input panel's and the bottom one the header's.
        let visibleMinY = historyNode.insets.top
        let visibleMaxY = historyNode.bounds.height - historyNode.insets.bottom
        var showsMessages = false
        var showsBar = false
        historyNode.forEachVisibleItemNode { itemNode in
            if let barNode = itemNode as? ChatUnreadItemNode {
                if let frame = historyNode.itemNodeFrame(barNode), frame.maxY > visibleMinY, frame.minY < visibleMaxY {
                    showsBar = true
                }
            } else if itemNode is ChatMessageItemView {
                showsMessages = true
            }
        }
        return showsMessages && !showsBar
    }
}
