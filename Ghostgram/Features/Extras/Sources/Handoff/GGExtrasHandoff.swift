import Foundation
import UIKit
import Postbox
import TelegramCore
import AccountContext
import GGHooks

/// Handoff: the chat, forum topic or chat info on screen is offered to Timgram for Mac (GGHandoffActivity).
/// A screen that can't be offered (secret chat, comments, own profile, Settings…) ends the previous offer;
/// peek previews change nothing. The offer ends when the screen that made it disappears, unless another
/// screen has already replaced it. A chat's offer carries the lowest message on screen, so the other device
/// opens there and doesn't read further down; it is refreshed while the chat scrolls.
enum GGExtrasHandoff {
    /// Fills in the chat's position whenever the system saves the offer (before another device takes it).
    private final class PositionDelegate: NSObject, NSUserActivityDelegate {
        private let lowestVisibleMessage: () -> MessageIndex?

        init(lowestVisibleMessage: @escaping () -> MessageIndex?) {
            self.lowestVisibleMessage = lowestVisibleMessage
        }

        func userActivityWillSave(_ userActivity: NSUserActivity) {
            let read = self.lowestVisibleMessage
            let message = Thread.isMainThread ? read() : DispatchQueue.main.sync(execute: read)
            GGHandoffActivity.update(userActivity, message: message)
        }
    }

    private static var current: NSUserActivity?
    private static var positionDelegate: PositionDelegate?
    private static weak var owner: UIViewController?
    private static var refreshTimer: Timer?
    private static var sentMessage: MessageIndex?

    static func register() {
        GGHandoffHooks.screen.register({ screen in
            GGExtrasHandoff.handle(screen)
        }, order: 100)
    }

    private static func handle(_ screen: GGHandoffScreen) {
        if !screen.appeared {
            if let controller = screen.controller, GGExtrasHandoff.owner === controller {
                GGExtrasHandoff.end()
            }
            return
        }
        if case .chat(_, isPreview: true) = screen.kind {
            return
        }
        guard let target = GGExtrasHandoff.target(screen) else {
            GGExtrasHandoff.end()
            return
        }
        GGExtrasHandoff.end()
        let lowestVisibleMessage = screen.lowestVisibleMessage
        let message = lowestVisibleMessage?()
        let activity = GGHandoffActivity.make(GGHandoffActivity.Target(screen: target.screen, accountPeerId: target.accountPeerId, peerId: target.peerId, threadId: target.threadId, message: message))
        GGExtrasHandoff.current = activity
        GGExtrasHandoff.owner = screen.controller
        GGExtrasHandoff.sentMessage = message
        activity.becomeCurrent()
        if let lowestVisibleMessage {
            let delegate = PositionDelegate(lowestVisibleMessage: lowestVisibleMessage)
            GGExtrasHandoff.positionDelegate = delegate
            activity.delegate = delegate
            // The system saves the offer only when told it changed: tell it once the position moves.
            let timer = Timer(timeInterval: 1.0, repeats: true) { _ in
                guard let activity = GGExtrasHandoff.current else {
                    return
                }
                let message = lowestVisibleMessage()
                if message != GGExtrasHandoff.sentMessage {
                    GGExtrasHandoff.sentMessage = message
                    activity.needsSave = true
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            GGExtrasHandoff.refreshTimer = timer
        }
    }

    private static func target(_ screen: GGHandoffScreen) -> GGHandoffActivity.Target? {
        let accountPeerId = screen.context.account.peerId
        switch screen.kind {
        case let .chat(chatLocation, _):
            switch chatLocation {
            case let .peer(id: peerId):
                if peerId.namespace == Namespaces.Peer.SecretChat {
                    return nil
                }
                return GGHandoffActivity.Target(screen: .chat, accountPeerId: accountPeerId, peerId: peerId, threadId: nil)
            case let .replyThread(message):
                if !message.isForumPost {
                    return nil
                }
                return GGHandoffActivity.Target(screen: .chat, accountPeerId: accountPeerId, peerId: message.peerId, threadId: message.threadId)
            default:
                return nil
            }
        case let .info(peerId, chatLocation, isOwn):
            if isOwn || peerId.namespace == Namespaces.Peer.SecretChat {
                return nil
            }
            if case .replyThread = chatLocation {
                return nil
            }
            return GGHandoffActivity.Target(screen: .info, accountPeerId: accountPeerId, peerId: peerId, threadId: nil)
        }
    }

    private static func end() {
        GGExtrasHandoff.refreshTimer?.invalidate()
        GGExtrasHandoff.refreshTimer = nil
        GGExtrasHandoff.sentMessage = nil
        GGExtrasHandoff.current?.delegate = nil
        GGExtrasHandoff.positionDelegate = nil
        GGExtrasHandoff.current?.invalidate()
        GGExtrasHandoff.current = nil
        GGExtrasHandoff.owner = nil
    }
}
