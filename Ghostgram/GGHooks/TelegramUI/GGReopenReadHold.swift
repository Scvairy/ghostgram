// Compiled into TelegramUI (filegroup //Ghostgram/GGHooks:TelegramUIHookSources). Reads held on return
// (GGMessagesSettings.holdReadsOnReturn): a chat that was on screen when the app went to the background, or one a
// session restore reopens (`GGReopenReadHold.hold`), marks nothing read when the app comes back, neither on this
// device nor on the server. While held, the chat's «Unread Messages» separator stands at the live read edge (above
// the first message that came in since), and a «Mark as read» button rides at its trailing end; once the separator
// scrolls up past the navigation bar, the button stays pinned under it, as the date headers do. The separator stays
// where it was after the hold ends, until the chat is left. The hold ends when the button is tapped, when a message
// is sent from the chat, and when the chat is left (pushed over or popped; a modal over it is not leaving). A chat
// left while held keeps its messages unread.

import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import TelegramPresentationData
import AccountContext
import ChatMessageItemImpl
import ChatMessageItemView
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
        GGChatScreenHooks.overlays.register({ screen in
            guard !screen.isPreview, let chat = screen.controller as? ChatControllerImpl, screen.chatLocation.peerId != nil else {
                return []
            }
            return [GGReopenReadHoldOverlay(chat: chat)]
        })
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
        guard case .standard(.default) = chat.presentationInterfaceState.mode, chat.chatLocation.peerId != nil else {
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
        return combineLatest(GGReopenReadHold.box(chat).isHeld.get(), GGMessagesSettings.holdReadsOnReturn.signal)
        |> map { isHeld, isEnabled in
            return isHeld && isEnabled
        }
        |> distinctUntilChanged
    }
}

/// GHOST hook target: ChatControllerImpl, in the signal that decides whether the chat may read its history.
func ggReopenReadsHeld(_ chat: ChatControllerImpl) -> Signal<Bool, NoError> {
    return GGReopenReadHold.signal(chat)
}

/// The read edge a history list draws its unread separator at. Upstream fixes the read state when the chat opens, so
/// messages that come in while it is open never get a separator; a held chat reads nothing, so its live read state
/// still marks where the user left off. Main thread.
final class GGHeldUnreadEdge {
    let isHeld = Promise<Bool>(false)
    /// The separator's index while it is moved to the held read edge.
    fileprivate(set) var maxReadIndex: MessageIndex?
    fileprivate var pinnedReadStates: MessageHistoryViewReadState?
    fileprivate var lastVersion: Int?
    fileprivate weak var boundChat: ChatControllerImpl?
}

private func ggReadStatesHaveUnread(_ readStates: MessageHistoryViewReadState?) -> Bool {
    guard let readStates, case let .peer(states) = readStates else {
        return false
    }
    return states.values.contains(where: { $0.count > 0 })
}

/// GHOST hook target: ChatHistoryListNodeImpl, on the history views before they become entries.
func ggUnreadSeparatorAtHeldEdge(_ updates: Signal<(ChatHistoryViewUpdate, Int, ChatHistoryLocationInput?, ClosedRange<Int32>?, Set<MessageId>), NoError>, edge: GGHeldUnreadEdge) -> Signal<(ChatHistoryViewUpdate, Int, ChatHistoryLocationInput?, ClosedRange<Int32>?, Set<MessageId>), NoError> {
    return combineLatest(queue: .mainQueue(), updates, edge.isHeld.get() |> distinctUntilChanged)
    |> map { update, isHeld in
        let isRepeat = edge.lastVersion == update.1
        edge.lastVersion = update.1
        guard case let .HistoryView(view, type, scrollPosition, flashIndicators, originalScrollPosition, initialData, id) = update.0 else {
            return update
        }
        if isHeld, ggReadStatesHaveUnread(view.transientReadStates) {
            edge.pinnedReadStates = view.transientReadStates
        }
        guard let pinnedReadStates = edge.pinnedReadStates else {
            edge.maxReadIndex = nil
            return update
        }
        let pinnedView = MessageHistoryView(base: view, fixed: pinnedReadStates, transient: view.transientReadStates)
        edge.maxReadIndex = pinnedView.maxReadIndex
        if isRepeat {
            // Only the hold changed: the same view again, without its scroll.
            return (.HistoryView(view: pinnedView, type: .Generic(type: .Generic), scrollPosition: nil, flashIndicators: false, originalScrollPosition: nil, initialData: initialData, id: id), update.1, update.2, update.3, update.4)
        }
        return (.HistoryView(view: pinnedView, type: type, scrollPosition: scrollPosition, flashIndicators: flashIndicators, originalScrollPosition: originalScrollPosition, initialData: initialData, id: id), update.1, update.2, update.3, update.4)
    }
}

private final class GGReopenReadHoldOverlay: NSObject, GGChatOverlay {
    private static let buttonHeight: CGFloat = 24.0
    /// Centres the pinned button on the floating date header's line.
    private static let pinnedTopInset: CGFloat = 5.0
    private static let trailingInset: CGFloat = 10.0

    let node: ASDisplayNode
    let placement: GGChatOverlayPlacement = .aboveHistory

    private weak var chat: ChatControllerImpl?
    private let button: UIButton
    private var isActive = false
    private var isButtonShown = false
    private var stateDisposable: Disposable?
    private var lastLayout: (CGRect, UIEdgeInsets)?
    private var displayLink: CADisplayLink?
    private var appliedTheme: PresentationTheme?

    init(chat: ChatControllerImpl) {
        self.chat = chat
        self.node = GGReopenReadHoldNode()
        self.button = UIButton(type: .system)
        super.init()

        self.node.isHidden = true
        self.button.alpha = 0.0
        self.button.titleLabel?.font = Font.semibold(13.0)
        self.button.layer.cornerRadius = GGReopenReadHoldOverlay.buttonHeight / 2.0
        self.button.clipsToBounds = true
        self.button.setTitle(GGStrings.Chats.ReadHold.markAsRead, for: .normal)
        self.button.accessibilityLabel = GGStrings.Chats.ReadHold.markAsRead
        self.button.addTarget(self, action: #selector(self.buttonPressed), for: .touchUpInside)
        self.node.view.addSubview(self.button)

        guard let peerId = chat.chatLocation.peerId else {
            return
        }
        let hasUnread = chat.context.engine.data.subscribe(TelegramEngine.EngineData.Item.Messages.PeerReadCounters(id: peerId))
        |> map { counters -> Bool in
            return counters.isUnread
        }
        |> distinctUntilChanged
        self.stateDisposable = (combineLatest(GGReopenReadHold.signal(chat), hasUnread)
        |> deliverOnMainQueue).start(next: { [weak self] isHeld, hasUnread in
            self?.setActive(isHeld && hasUnread)
        })
    }

    deinit {
        self.stateDisposable?.dispose()
        self.displayLink?.invalidate()
    }

    private func setActive(_ isActive: Bool) {
        if self.isActive == isActive {
            return
        }
        self.isActive = isActive
        self.node.isHidden = !isActive
        if isActive {
            let displayLink = CADisplayLink(target: GGReopenReadHoldDisplayLinkTarget(overlay: self), selector: #selector(GGReopenReadHoldDisplayLinkTarget.tick))
            displayLink.add(to: .main, forMode: .common)
            self.displayLink = displayLink
        } else {
            self.displayLink?.invalidate()
            self.displayLink = nil
        }
        self.updateButton()
    }

    func updateLayout(bounds: CGRect, insets: UIEdgeInsets, transition: ContainedViewLayoutTransition) {
        self.lastLayout = (bounds, insets)
        if let chat = self.chat, chat.isNodeLoaded {
            let edge = chat.chatDisplayNode.historyNode.ggHeldUnreadEdge
            if edge.boundChat !== chat {
                edge.boundChat = chat
                edge.isHeld.set(GGReopenReadHold.signal(chat))
            }
        }
        self.updateButton()
    }

    /// Rides at the trailing end of the unread separator; pinned under the navigation bar once the separator is above
    /// it, and hidden while the user is above the separator.
    fileprivate func updateButton() {
        guard self.isActive, let chat = self.chat, chat.isNodeLoaded, let (bounds, insets) = self.lastLayout else {
            self.setButtonShown(false)
            return
        }
        let historyNode = chat.chatDisplayNode.historyNode
        let maxReadIndex = historyNode.ggHeldUnreadEdge.maxReadIndex
        let height = GGReopenReadHoldOverlay.buttonHeight
        let pinnedY = insets.top + GGReopenReadHoldOverlay.pinnedTopInset

        var separatorY: CGFloat?
        var hasMessages = false
        var hasUnreadMessages = false
        historyNode.forEachVisibleItemNode { itemNode in
            if let itemNode = itemNode as? ChatUnreadItemNode {
                let frame = itemNode.backgroundNode.layer.convert(itemNode.backgroundNode.bounds, to: self.node.layer)
                separatorY = floor(frame.midY - height / 2.0)
            } else if let itemNode = itemNode as? ChatMessageItemView, let item = itemNode.item {
                hasMessages = true
                if let maxReadIndex, item.message.index > maxReadIndex {
                    hasUnreadMessages = true
                }
            }
        }

        let y: CGFloat
        if let separatorY {
            y = max(separatorY, pinnedY)
        } else if hasUnreadMessages || !hasMessages || maxReadIndex == nil {
            y = pinnedY
        } else {
            self.setButtonShown(false)
            return
        }
        if y + height > bounds.height - insets.bottom {
            self.setButtonShown(false)
            return
        }

        let theme = chat.presentationData.theme
        if self.appliedTheme !== theme {
            self.appliedTheme = theme
            self.button.setTitleColor(theme.list.itemCheckColors.foregroundColor, for: .normal)
            self.button.backgroundColor = theme.list.itemCheckColors.fillColor
        }
        let maxWidth = max(0.0, bounds.width - insets.left - insets.right - GGReopenReadHoldOverlay.trailingInset * 2.0)
        let titleWidth = self.button.titleLabel?.sizeThatFits(CGSize(width: maxWidth, height: height)).width ?? 0.0
        let width = min(ceil(titleWidth) + 24.0, maxWidth)
        let frame = CGRect(x: bounds.width - insets.right - GGReopenReadHoldOverlay.trailingInset - width, y: y, width: width, height: height)
        if self.button.frame != frame {
            self.button.frame = frame
        }
        self.setButtonShown(true)
    }

    private func setButtonShown(_ isShown: Bool) {
        if self.isButtonShown == isShown {
            return
        }
        self.isButtonShown = isShown
        self.button.isUserInteractionEnabled = isShown
        UIView.animate(withDuration: 0.15, animations: {
            self.button.alpha = isShown ? 1.0 : 0.0
        })
    }

    @objc private func buttonPressed() {
        guard let chat = self.chat else {
            return
        }
        GGReopenReadHold.release(chat)
    }
}

/// Keeps the display link from retaining the overlay.
private final class GGReopenReadHoldDisplayLinkTarget: NSObject {
    private weak var overlay: GGReopenReadHoldOverlay?

    init(overlay: GGReopenReadHoldOverlay) {
        self.overlay = overlay
    }

    @objc func tick() {
        self.overlay?.updateButton()
    }
}

/// Lets touches outside the button through to the chat.
private final class GGReopenReadHoldNode: ASDisplayNode {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let result = super.hitTest(point, with: event)
        if result === self.view {
            return nil
        }
        return result
    }
}
