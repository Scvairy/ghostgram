// One press of Send sends once. Upstream empties the composer and closes the photo picker only when the new message shows
// up in the chat's history. While that history is loading (a weak connection), both stay on screen and Send works again.
import Foundation
import UIKit
import Display
import SwiftSignalKit
import LegacyMediaPickerUI

private var ggSendOnceKey: UInt8 = 0

/// Runs `action` at most once, whoever asks first: the history's update or the time limit.
final class GGOneShot {
    private var action: (() -> Void)?

    init(_ action: @escaping () -> Void) {
        self.action = action
    }

    var isPending: Bool {
        return self.action != nil
    }

    @discardableResult
    func run() -> Bool {
        guard let action = self.action else {
            return false
        }
        self.action = nil
        action()
        return true
    }
}

final class GGMediaSend {
    let itemIds: Set<String>
    fileprivate var isEnqueued = false
    private let close: GGOneShot
    private let closed: (GGMediaSend) -> Void

    fileprivate init(itemIds: Set<String>, close: @escaping () -> Void, closed: @escaping (GGMediaSend) -> Void) {
        self.itemIds = itemIds
        self.close = GGOneShot(close)
        self.closed = closed
    }

    fileprivate func finish() {
        if self.close.run() {
            self.closed(self)
        }
    }

    /// The messages are in the local database: the picker does not wait for the history any longer than this.
    func didEnqueue() {
        Queue.mainQueue().after(0.7) {
            self.finish()
        }
    }
}

private final class GGSendOnceBox: NSObject {
    var clearText: GGOneShot?
    var isTextAccepted = false
    var mediaSends: [GGMediaSend] = []

    static func of(_ owner: AnyObject) -> GGSendOnceBox {
        if let box = objc_getAssociatedObject(owner, &ggSendOnceKey) as? GGSendOnceBox {
            return box
        }
        let box = GGSendOnceBox()
        objc_setAssociatedObject(owner, &ggSendOnceKey, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return box
    }
}

// MARK: - Text

/// GHOST hook target: ChatControllerNode.sendCurrentMessage. The text in the field was already sent.
func ggIsSentTextStillInField(_ node: ChatControllerNode) -> Bool {
    let box = GGSendOnceBox.of(node)
    return box.isTextAccepted && box.clearText?.isPending == true
}

/// GHOST hook target: ChatControllerNode.sendCurrentMessage. The field is emptied once, so a late history update never
/// wipes what was typed after it.
func ggClearFieldOnce(_ node: ChatControllerNode, _ clear: @escaping () -> Void) -> () -> Void {
    let box = GGSendOnceBox.of(node)
    let clearText = GGOneShot(clear)
    box.clearText = clearText
    box.isTextAccepted = false
    return {
        clearText.run()
    }
}

/// GHOST hook target: ChatControllerNode.sendCurrentMessage. A refused text stays in the field.
func ggTextSendAnswered(_ node: ChatControllerNode, isAccepted: Bool) {
    let box = GGSendOnceBox.of(node)
    // A business link or a quick reply is no message of a history: upstream alone decides what happens to its text.
    if case .customChatContents = node.chatPresentationInterfaceState.subject {
        return
    }
    box.isTextAccepted = isAccepted
    guard isAccepted, let clearText = box.clearText else {
        return
    }
    Queue.mainQueue().after(0.3) { [weak node] in
        if clearText.run() {
            node?.requestLayout(.animated(duration: 0.2, curve: .easeInOut))
        }
    }
}

// MARK: - Photos, videos and files of the picker

/// GHOST hook target: ChatControllerImpl.commitEnqueueMediaMessages. nil when these items are already on their way,
/// otherwise the completion that closes the picker once.
func ggBeginMediaSend(_ controller: ChatControllerImpl, items: [LegacyAssetPickerEnqueueMessage], completion: @escaping () -> Void) -> (() -> Void)? {
    let box = GGSendOnceBox.of(controller)
    let itemIds = Set(items.compactMap(\.uniqueId))
    if !itemIds.isEmpty, box.mediaSends.contains(where: { $0.isEnqueued && itemIds.isSubset(of: $0.itemIds) }) {
        return nil
    }
    box.mediaSends.removeAll(where: { !$0.isEnqueued })
    let send = GGMediaSend(itemIds: itemIds, close: completion, closed: { [weak box] send in
        // Taps made while the picker is closing are still the first press.
        Queue.mainQueue().after(1.0) {
            box?.mediaSends.removeAll(where: { $0 === send })
        }
    })
    box.mediaSends.append(send)
    return {
        send.finish()
    }
}

/// GHOST hook target: ChatControllerImpl.sendMessages, past its refusals and the schedule picker.
func ggMediaSendWillEnqueue(_ controller: ChatControllerImpl) -> GGMediaSend? {
    guard let send = GGSendOnceBox.of(controller).mediaSends.last(where: { !$0.isEnqueued }) else {
        return nil
    }
    send.isEnqueued = true
    return send
}
