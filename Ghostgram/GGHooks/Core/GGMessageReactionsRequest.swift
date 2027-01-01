// Compiled into TelegramCore (filegroup //Ghostgram/GGHooks:TelegramCoreHookSources).
// Who reacted to a message, asked for by the notification extension: a push about a reaction does not say which
// custom emoji it is, and the poll may not bring the reaction (a channel's difference carries none). The extension
// has no `Account`, which `_internal_refreshMessageReactions` needs. The request lives here because the API layer is
// TelegramCore's own.

import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi

public enum GGMessageReactionsRequest {
    /// The latest reactions to the message as the server has them, nothing stored; nil when it did not answer.
    public static func recentPeers(postbox: Postbox, network: Network, messageId: MessageId) -> Signal<[ReactionsMessageAttribute.RecentPeer]?, NoError> {
        return postbox.transaction { transaction -> Api.InputPeer? in
            return transaction.getPeer(messageId.peerId).flatMap(apiInputPeer)
        }
        |> mapToSignal { inputPeer -> Signal<[ReactionsMessageAttribute.RecentPeer]?, NoError> in
            guard let inputPeer else {
                return .single(nil)
            }
            return network.request(Api.functions.messages.getMessagesReactions(peer: inputPeer, id: [messageId.id]))
            |> map { updates -> [ReactionsMessageAttribute.RecentPeer]? in
                for update in updates.allUpdates {
                    if case let .updateMessageReactions(data) = update, data.msgId == messageId.id {
                        return ReactionsMessageAttribute(apiReactions: data.reactions).recentPeers
                    }
                }
                return nil
            }
            |> `catch` { _ -> Signal<[ReactionsMessageAttribute.RecentPeer]?, NoError> in
                return .single(nil)
            }
        }
    }
}
