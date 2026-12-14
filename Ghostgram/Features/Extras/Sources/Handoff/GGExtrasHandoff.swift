import Foundation
import UIKit
import Display
import Postbox
import TelegramCore
import AccountContext
import GGHooks

/// Handoff: the chat on screen is offered to Timgram for Mac (GGHandoffActivity). Secret chats, threads and
/// peek previews are not offered; a modal over the chat keeps the offer, leaving the chat ends it.
enum GGExtrasHandoff {
    private static var current: NSUserActivity?
    private static var currentPeerId: PeerId?

    static func register() {
        GGChatScreenHooks.lifecycle.register({ event, screen in
            GGExtrasHandoff.handle(event, screen: screen)
        }, order: 100)
    }

    private static func handle(_ event: GGChatScreenEvent, screen: GGChatScreen) {
        if screen.isPreview {
            return
        }
        guard case let .peer(id: peerId) = screen.chatLocation else {
            return
        }
        switch event {
        case .willAppear:
            break
        case .didAppear:
            if peerId.namespace == Namespaces.Peer.SecretChat {
                GGExtrasHandoff.end()
                return
            }
            let activity = GGHandoffActivity.makeChat(accountPeerId: screen.context.account.peerId, peerId: peerId)
            GGExtrasHandoff.current?.invalidate()
            GGExtrasHandoff.current = activity
            GGExtrasHandoff.currentPeerId = peerId
            activity.becomeCurrent()
        case .willDisappear:
            weak let controller = screen.controller
            // A modal over the chat leaves it at the top of its navigation stack; a push or a pop does not.
            DispatchQueue.main.async {
                if let controller = controller, let navigationController = controller.navigationController as? NavigationController, navigationController.viewControllers.last === controller {
                    return
                }
                if GGExtrasHandoff.currentPeerId == peerId {
                    GGExtrasHandoff.end()
                }
            }
        }
    }

    private static func end() {
        GGExtrasHandoff.current?.invalidate()
        GGExtrasHandoff.current = nil
        GGExtrasHandoff.currentPeerId = nil
    }
}
