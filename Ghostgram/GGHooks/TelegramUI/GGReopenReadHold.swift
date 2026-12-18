// Compiled into TelegramUI (filegroup //Ghostgram/GGHooks:TelegramUIHookSources). Reads held on return
// (GGMessagesSettings.holdReadsOnReturn): a chat that was on screen when the app went to the background, or one a
// session restore reopens (`GGReopenReadHold.hold`), marks nothing read when the app comes back, neither on this
// device nor on the server. A «Mark as read» button over the chat shows while it is held and has unread messages.
// The hold ends when the button is tapped, when a message is sent from the chat, and when the chat is left (pushed
// over or popped; a modal over it is not leaving). A chat left while held keeps its messages unread.

import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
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

private final class GGReopenReadHoldOverlay: NSObject, GGChatOverlay {
    let node: ASDisplayNode
    let placement: GGChatOverlayPlacement = .aboveHistory

    private weak var chat: ChatControllerImpl?
    private let button: UIButton
    private var isVisible = false
    private var stateDisposable: Disposable?
    private var lastLayout: (CGRect, UIEdgeInsets)?

    init(chat: ChatControllerImpl) {
        self.chat = chat
        self.node = GGReopenReadHoldNode()
        self.button = UIButton(type: .system)
        super.init()

        self.node.isHidden = true
        self.button.titleLabel?.font = Font.semibold(15.0)
        self.button.layer.cornerRadius = 18.0
        self.button.clipsToBounds = true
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
            self?.setVisible(isHeld && hasUnread)
        })
    }

    deinit {
        self.stateDisposable?.dispose()
    }

    private func setVisible(_ isVisible: Bool) {
        if self.isVisible == isVisible {
            return
        }
        self.isVisible = isVisible
        if isVisible {
            self.node.isHidden = false
            self.node.alpha = 0.0
            if let (bounds, insets) = self.lastLayout {
                self.updateLayout(bounds: bounds, insets: insets, transition: .immediate)
            }
        }
        ContainedViewLayoutTransition.animated(duration: 0.2, curve: .easeInOut).updateAlpha(node: self.node, alpha: isVisible ? 1.0 : 0.0, completion: { [weak self] _ in
            guard let self, !self.isVisible else {
                return
            }
            self.node.isHidden = true
        })
    }

    func updateLayout(bounds: CGRect, insets: UIEdgeInsets, transition: ContainedViewLayoutTransition) {
        self.lastLayout = (bounds, insets)
        if !self.isVisible {
            return
        }
        let theme = self.chat?.presentationData.theme ?? defaultPresentationTheme
        self.button.setTitle(GGStrings.Chats.ReadHold.markAsRead, for: .normal)
        self.button.setTitleColor(theme.list.itemCheckColors.foregroundColor, for: .normal)
        self.button.backgroundColor = theme.list.itemCheckColors.fillColor
        self.button.accessibilityLabel = GGStrings.Chats.ReadHold.markAsRead

        let maxWidth = bounds.width - insets.left - insets.right - 32.0
        let titleSize = self.button.titleLabel?.sizeThatFits(CGSize(width: maxWidth, height: 36.0)) ?? .zero
        let width = min(max(ceil(titleSize.width) + 36.0, 120.0), maxWidth)
        let frame = CGRect(x: insets.left + floor((bounds.width - insets.left - insets.right - width) / 2.0), y: bounds.height - insets.bottom - 36.0 - 12.0, width: width, height: 36.0)
        transition.updateFrame(view: self.button, frame: frame)
    }

    @objc private func buttonPressed() {
        guard let chat = self.chat else {
            return
        }
        GGReopenReadHold.release(chat)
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
