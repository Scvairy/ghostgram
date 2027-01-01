// A chat reopened or expanded from preview holds reads until the unread row is tapped, a message is sent or the chat is left.
// Where ghost mode keeps read receipts, a chat always holds its reads: only the unread row or the read button ends them.
import Foundation
import UIKit
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import AccountContext
import GGCore
import GGHooks
import GGFeaturesShared

private var ggReopenReadHoldKey: UInt8 = 0

private final class GGReopenReadHoldBox: NSObject {
    let isHeld = ValuePromise<Bool>(false, ignoreRepeated: true)
    var value = false {
        didSet {
            self.isHeld.set(self.value)
        }
    }
}

enum GGReopenReadHold {
    private static let chats = NSHashTable<ChatControllerImpl>.weakObjects()

    static func register() {
        GGChatScreenHooks.lifecycle.register({ event, screen in
            guard !screen.isPreview, let chat = screen.controller as? ChatControllerImpl else {
                return
            }
            switch event {
            case .willAppear, .didAppear:
                GGReopenReadHold.chats.add(chat)
            case .willDisappear:
                if !GGReopenReadHold.isHeld(chat) {
                    return
                }
                // A modal over the chat leaves it at the top of its navigation stack; a push or a pop does not.
                // Decide after the transition has started.
                weak let weakChat = chat
                DispatchQueue.main.async {
                    guard let chat = weakChat else {
                        return
                    }
                    if let navigationController = chat.navigationController as? NavigationController, navigationController.viewControllers.last === chat {
                        return
                    }
                    GGReopenReadHold.release(chat)
                }
            }
        }, order: 300)
        GGLifecycleHooks.applicationDidEnterBackground.register({
            if !GGMessagesSettings.holdReadsOnReturn.value {
                return
            }
            for chat in GGReopenReadHold.chats.allObjects where chat.isOnScreen {
                GGReopenReadHold.hold(chat)
            }
        }, order: 300)
        GGOutgoingHooks.didEnqueue.register({ context, _ in
            DispatchQueue.main.async {
                for chat in GGReopenReadHold.chats.allObjects where chat.context.account.id == context.account.id && chat.chatLocation.peerId == context.peerId {
                    GGReopenReadHold.release(chat)
                }
            }
        }, order: 300)
    }

    private static func box(_ chat: ChatControllerImpl) -> GGReopenReadHoldBox {
        if let box = objc_getAssociatedObject(chat, &ggReopenReadHoldKey) as? GGReopenReadHoldBox {
            return box
        }
        let box = GGReopenReadHoldBox()
        objc_setAssociatedObject(chat, &ggReopenReadHoldKey, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return box
    }

    static func isHeld(_ chat: ChatControllerImpl) -> Bool {
        return GGReopenReadHold.box(chat).value
    }

    /// Holds a chat's reads until the button, a send or leaving it ends the hold. Main thread.
    static func hold(_ chat: ChatControllerImpl) {
        if !GGMessagesSettings.holdReadsOnReturn.value {
            return
        }
        // When expanding a preview, the presentation state follows the controller mode after the push.
        guard case .standard(.default) = chat.mode, chat.chatLocation.peerId != nil else {
            return
        }
        GGReopenReadHold.chats.add(chat)
        GGReopenReadHold.box(chat).value = true
    }

    static func release(_ chat: ChatControllerImpl) {
        GGReopenReadHold.box(chat).value = false
    }

    /// Whether the chat's reads are held; switching the setting off lets held chats read again.
    static func signal(_ chat: ChatControllerImpl) -> Signal<Bool, NoError> {
        return combineLatest(GGReopenReadHold.box(chat).isHeld.get(), GGMessagesSettings.holdReadsOnReturn.signal, GGGhostReads.areHidden(chat))
        |> map { isHeld, isEnabled, isHidden in
            return isHidden || (isHeld && isEnabled)
        }
        |> distinctUntilChanged
    }
}

/// GHOST hook target: ChatControllerImpl, in the signal that decides whether the chat may read its history.
func ggReopenReadsHeld(_ chat: ChatControllerImpl) -> Signal<Bool, NoError> {
    return GGReopenReadHold.signal(chat)
}

/// A history update and its unread counter can arrive in either order on unlock.
/// Once placed, keep the separator on the same message until the hold ends or all messages are read.
final class GGHeldUnreadEdge {
    fileprivate enum State: Equatable {
        case normal
        case peer(PeerId, EnginePeerReadCounters)
        case thread(Int)

        var hasUnread: Bool {
            switch self {
            case .normal: return false
            case let .peer(_, counters): return counters.count > 0
            case let .thread(count): return count > 0
            }
        }
    }

    fileprivate let state = Promise<State>(.normal)
    fileprivate var current: State = .normal {
        didSet {
            if self.held { self.hasHeld = true }
            if self.hasHeld && !self.current.hasUnread { self.isOpeningEdgeStale = true }
            if !self.current.hasUnread { self.readUpTo = nil }
            if !self.current.hasUnread { self.firstUnread = nil }
            if self.current != oldValue { self.updateReadButton() }
        }
    }
    private var firstUnread: MessageIndex?
    fileprivate var lastVersion: Int?
    private weak var chat: ChatControllerImpl?
    private var hasHeld = false
    /// The chat was read since it opened: the read edge its history opened with is not the live one any more.
    private var isOpeningEdgeStale = false
    private var openingEdge: MessageIndex?
    /// The last message a tap has read while the chat stays held: the unread messages start after it.
    private var readUpTo: MessageIndex?
    private let readButton = GGReadButtonVisibility()
    private var held: Bool { self.current != .normal }

    func bind(_ chat: ChatControllerImpl?) {
        guard let chat else { return }
        self.chat = chat
        let context = chat.context
        let location = chat.chatLocation
        let holder = chat.chatLocationContextHolder
        let foreground = context.sharedContext.applicationBindings.applicationInForeground
        self.state.set(combineLatest(GGReopenReadHold.signal(chat), foreground)
        |> mapToSignal { held, _ -> Signal<State, NoError> in
            guard held else { return .single(.normal) }
            if case let .peer(peerId) = location {
                return context.engine.data.subscribe(TelegramEngine.EngineData.Item.Messages.PeerReadCounters(id: peerId))
                |> map { .peer(peerId, $0) }
            }
            return context.chatLocationUnreadCount(for: location, contextHolder: holder)
            |> map { .thread($0) }
        })
    }

    func separatorIndex(in view: MessageHistoryView) -> MessageIndex? {
        guard self.hasHeld else { return view.maxReadIndex }
        guard self.current.hasUnread, !view.isAnchorOnlyWhileLoading else { return nil }
        if self.firstUnread == nil {
            self.firstUnread = self.findFirstUnread(in: view)
        }
        if self.firstUnread == nil && !self.isOpeningEdgeStale, let chat = self.chat, GGGhostReads.isHidden(chat) {
            // A long unread topic opens away from its newest message, where the counter alone can't place the edge.
            self.openingEdge = view.maxReadIndex
            return view.maxReadIndex
        }
        guard let firstUnread = self.firstUnread, let first = view.entries.first, let last = view.entries.last,
              first.index <= firstUnread, firstUnread <= last.index else { return nil }
        return firstUnread.peerLocalPredecessor()
    }

    private func findFirstUnread(in view: MessageHistoryView) -> MessageIndex? {
        switch self.current {
        case .normal:
            return nil
        case let .peer(peerId, counters):
            for entry in view.entries where entry.message.id.peerId == peerId {
                let message = entry.message
                guard message.id.namespace == Namespaces.Message.Cloud || message.id.namespace == Namespaces.Message.SecretIncoming,
                      !message.flags.intersection(.IsIncomingMask).isEmpty,
                      !counters.isIncomingMessageIndexRead(message.index), self.readUpTo.map({ message.index > $0 }) ?? true else { continue }
                if entry.index == view.entries.first?.index && (view.earlierId != nil || view.holeEarlier) {
                    // An all-unread history page may begin well after the actual boundary.
                    return nil
                }
                return message.index
            }
        case let .thread(count):
            if let readUpTo = self.readUpTo {
                guard let first = view.entries.first, first.index <= readUpTo else { return nil }
                return view.entries.first(where: { $0.index > readUpTo && !$0.message.flags.intersection(.IsIncomingMask).isEmpty })?.index
            }
            guard count > 0, view.laterId == nil, !view.holeLater else { return nil }
            var remaining = count
            for entry in view.entries.reversed() where !entry.message.flags.intersection(.IsIncomingMask).isEmpty {
                remaining -= 1
                if remaining == 0 { return entry.index }
            }
        }
        return nil
    }

    var action: (title: String, perform: () -> Void)? {
        guard self.held else { return nil }
        return (GGStrings.Chats.ReadHold.tapToRead, { [weak self] in
            guard let self, self.held, let chat = self.chat, chat.isNodeLoaded,
                  chat.chatDisplayNode.historyNode.ggHeldUnreadEdge === self else { return }
            if GGGhostReads.isHidden(chat) {
                GGReopenReadHold.release(chat)
                self.readOnScreen(chat)
                return
            }
            chat.chatDisplayNode.historyNode.readVisibleMessagesBeforeLeaving()
            GGReopenReadHold.release(chat)
        })
    }

    /// Reads up to the newest message on screen; the unread row moves below it.
    private func readOnScreen(_ chat: ChatControllerImpl) {
        let historyNode = chat.chatDisplayNode.historyNode
        historyNode.readVisibleMessagesBeforeLeaving()
        let onScreen = GGReadButtonVisibility.messagesOnScreen(historyNode)
        var visible = historyNode.ggVisibleReadIndex
        if visible.map({ !self.isUnread($0) }) ?? true {
            // Only a part of a tall message is on screen: the row was tapped to read it.
            visible = onScreen.filter({ !$0.flags.intersection(.IsIncomingMask).isEmpty }).map({ $0.index }).max() ?? visible
        }
        guard let visible else {
            return
        }
        self.readUpTo = visible
        self.firstUnread = nil
        self.isOpeningEdgeStale = true
        GGGhostReads.read(chat, upTo: visible, onScreen: onScreen.map({ $0.index }))
        self.updateReadButton()
    }

    /// Whether reading up to `index` would read anything new.
    private func isUnread(_ index: MessageIndex) -> Bool {
        if let readUpTo = self.readUpTo, index <= readUpTo {
            return false
        }
        if case let .peer(peerId, counters) = self.current, index.id.peerId == peerId, index.id.namespace == Namespaces.Message.Cloud || index.id.namespace == Namespaces.Message.SecretIncoming {
            return !counters.isIncomingMessageIndexRead(index)
        }
        if let firstUnread = self.firstUnread {
            return index >= firstUnread
        }
        if !self.isOpeningEdgeStale, let openingEdge = self.openingEdge {
            return index > openingEdge
        }
        return true
    }

    /// GHOST hook target: ChatHistoryListNodeImpl, whenever the list reports its content offset. Main thread.
    func updateReadButton() {
        guard let chat = self.chat, chat.isNodeLoaded, chat.chatDisplayNode.historyNode.ggHeldUnreadEdge === self, case .standard(.default) = chat.mode else {
            self.readButton.cancel()
            return
        }
        let showsUnread = chat.chatDisplayNode.historyNode.ggVisibleReadIndex.map({ self.isUnread($0) }) ?? false
        self.readButton.update(chat: chat, hasHeldUnread: self.current.hasUnread && showsUnread, perform: { [weak chat] in
            guard let chat, chat.isNodeLoaded else { return }
            chat.chatDisplayNode.historyNode.ggHeldUnreadEdge.action?.perform()
        })
    }
}

/// GHOST hook target: ChatHistoryListNodeImpl, on the history views before they become entries.
func ggUnreadSeparatorAtHeldEdge(_ updates: Signal<(ChatHistoryViewUpdate, Int, ChatHistoryLocationInput?, ClosedRange<Int32>?, Set<MessageId>), NoError>, edge: GGHeldUnreadEdge) -> Signal<(ChatHistoryViewUpdate, Int, ChatHistoryLocationInput?, ClosedRange<Int32>?, Set<MessageId>), NoError> {
    return combineLatest(queue: .mainQueue(), updates, edge.state.get() |> distinctUntilChanged)
    |> map { update, state in
        edge.current = state
        let isRepeat = edge.lastVersion == update.1
        edge.lastVersion = update.1
        guard isRepeat, case let .HistoryView(view, _, _, _, _, initialData, id) = update.0 else {
            return update
        }
        // A counter change must never replay a navigation or a previous scroll.
        return (.HistoryView(view: view, type: .Generic(type: .Generic), scrollPosition: nil, flashIndicators: false, originalScrollPosition: nil, initialData: initialData, id: id), update.1, update.2, update.3, update.4)
    }
}
