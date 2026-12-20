// Compiled into TelegramUI (filegroup //Ghostgram/GGHooks:TelegramUIHookSources): the call-site helpers of
// Handoff (GGHandoffActivity, GGHandoffHooks) in ChatController and AppDelegate.

import Foundation
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import AccountContext
import GGHooks

func ggRegisterHandoffChatObserver() {
    GGChatScreenHooks.lifecycle.register({ event, screen in
        guard let controller = screen.controller as? ChatControllerImpl else { return }
        let appeared: Bool
        switch event {
        case .willAppear: return
        case .didAppear: appeared = true
        case .willDisappear: appeared = false
        }
        GGHandoffHooks.notify(GGHandoffScreen(
            context: screen.context,
            kind: .chat(screen.chatLocation, isPreview: screen.isPreview),
            controller: controller,
            appeared: appeared,
            lowestVisibleMessage: { [weak controller] in
                guard let controller,
                      let index = controller.chatDisplayNode.historyNode.immediateScrollState()?.messageIndex,
                      index.id.namespace == Namespaces.Message.Cloud,
                      index.id.peerId == controller.chatLocation.peerId else { return nil }
                return index
            }
        ))
    }, order: 100)
}

/// A chat handed off (or restored, GGSessionRestore) at a message opens with that message at the bottom of the
/// screen (no highlight), so nothing below it is shown, and read, before the user scrolls. Each is consumed by the
/// first opening at it, or dropped after 5 s (an open chat scrolls to the message in place and never consumes it).
private let ggHandoffOpeningAnchors = Atomic<[MessageId: MessageIndex]>(value: [:])

func ggSetChatOpeningAnchor(_ message: MessageIndex) {
    let _ = ggHandoffOpeningAnchors.modify { anchors in
        var anchors = anchors
        anchors[message.id] = message
        return anchors
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
        let _ = ggHandoffOpeningAnchors.modify { anchors in
            var anchors = anchors
            if anchors[message.id] == message {
                anchors[message.id] = nil
            }
            return anchors
        }
    }
}

/// GHOST hook target: `ChatHistoryListNodeImpl` init — a chat handed off at a message loads the history around
/// the message's date, so a message this device doesn't have yet appears once its history is loaded (by id,
/// the chat would open elsewhere). nil = upstream (by id).
func ggHandoffSearchLocation(_ id: MessageId) -> ChatHistoryInitialSearchLocation? {
    guard let index = ggHandoffOpeningAnchors.with({ $0[id] }) else {
        return nil
    }
    return .index(index)
}

/// GHOST hook target: `chatHistoryViewForLocation`, `.InitialSearch` — the position of the message a chat
/// opens at; nil = upstream (centered).
func ggHandoffOpeningPosition(_ anchorIndex: MessageHistoryAnchorIndex) -> ListViewScrollPosition? {
    guard case let .message(index) = anchorIndex else {
        return nil
    }
    var matches = false
    let _ = ggHandoffOpeningAnchors.modify { anchors in
        var anchors = anchors
        if anchors[index.id] != nil {
            matches = true
            anchors[index.id] = nil
        }
        return anchors
    }
    return matches ? .top(0.0) : nil
}

/// GHOST hook target: `AppDelegate.handleUserActivity` — a chat, topic or chat info handed off from Timgram for
/// Mac opens in the account it was open in there; nothing happens if that account is not signed in here.
/// False = not a Handoff activity.
func ggHandleHandoffActivity(_ activity: NSUserActivity, sharedContext: Signal<SharedApplicationContext, NoError>, authorizedContext: @escaping () -> Signal<AuthorizedApplicationContext, NoError>, openChat: @escaping (AccountRecordId, PeerId, Int64?) -> Void) -> Bool {
    guard let target = GGHandoffActivity.target(from: activity) else {
        return false
    }
    let _ = (sharedContext
    |> take(1)
    |> mapToSignal { sharedApplicationContext in
        return sharedApplicationContext.sharedContext.activeAccountContexts
        |> take(1)
        |> map { activeAccounts in (sharedApplicationContext, activeAccounts) }
    }
    |> deliverOnMainQueue).start(next: { sharedApplicationContext, activeAccounts in
        guard let accountId = activeAccounts.accounts.first(where: { $0.1.account.peerId == target.accountPeerId })?.1.account.id else {
            return
        }
        if target.screen == .chat, target.message == nil {
            openChat(accountId, target.peerId, target.threadId)
            return
        }
        sharedApplicationContext.sharedContext.switchToAccount(id: accountId)
        let _ = (authorizedContext()
        |> filter { $0.context.account.id == accountId }
        |> take(1)
        |> mapToSignal { applicationContext in
            return applicationContext.context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: target.peerId))
            |> map { peer in (applicationContext, peer) }
        }
        |> deliverOnMainQueue).start(next: { applicationContext, peer in
            guard let peer else {
                openChat(accountId, target.peerId, target.threadId)
                return
            }
            let context = applicationContext.context
            switch target.screen {
            case .chat:
                guard let message = target.message else {
                    return
                }
                let messageId = message.id
                ggSetChatOpeningAnchor(message)
                let chatLocation: NavigateToChatControllerParams.Location
                if let threadId = target.threadId {
                    chatLocation = .replyThread(ChatReplyThreadMessage(peerId: target.peerId, threadId: threadId, channelMessageId: nil, isChannelPost: false, isForumPost: true, isMonoforumPost: false, maxMessage: nil, maxReadIncomingMessageId: nil, maxReadOutgoingMessageId: nil, unreadCount: 0, initialFilledHoles: IndexSet(), initialAnchor: .automatic, isNotAvailable: false))
                } else {
                    chatLocation = .peer(peer)
                }
                context.sharedContext.navigateToChatController(NavigateToChatControllerParams(navigationController: applicationContext.rootController, context: context, chatLocation: chatLocation, subject: .message(id: .id(messageId), highlight: nil, timecode: nil, setupReply: false)))
            case .info:
                Task { @MainActor in
                    if let controller = await context.sharedContext.makePeerInfoController(context: context, updatedPresentationData: nil, peer: peer, mode: .generic, avatarInitiallyExpanded: false, fromChat: false, requestsContext: nil) {
                        applicationContext.rootController.pushViewController(controller)
                    } else {
                        openChat(accountId, target.peerId, nil)
                    }
                }
            }
        })
    })
    return true
}
