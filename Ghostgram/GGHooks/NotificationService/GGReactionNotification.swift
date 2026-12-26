// Compiled into NotificationServiceExtensionLib (filegroup
// //Ghostgram/GGHooks:NotificationServiceHookSources). Pushes about a reaction to the account's own
// message: their `msg_id` is the message reacted to, not a new one.

import Foundation
import Postbox
import TelegramCore

/// Whether the payload is a push about a reaction (`REACT_*`, `CHAT_REACT_*`).
func ggIsReactionPush(payload: [String: Any]) -> Bool {
    if let locKey = payload["loc-key"] as? String, locKey.hasPrefix("REACT_") || locKey.hasPrefix("CHAT_REACT_") {
        return true
    }
    let aps = payload["aps"] as? [String: Any]
    return ["r", "react_emoji"].contains(where: { payload[$0] != nil || aps?[$0] != nil })
}

/// Whether the push is about a reaction to `message`. An own message is never announced as new, so a
/// push that names one is about a reaction even if the payload does not say so. Saved Messages is
/// left out: a reminder there is an own message.
func ggIsReactionPush(markedInPayload: Bool, message: Message, accountPeerId: PeerId) -> Bool {
    if markedInPayload {
        return true
    }
    return !message.flags.contains(.Incoming) && message.id.peerId != accountPeerId
}

/// The title of a push about a reaction: the server's, else the group's name, as a message from the
/// group has. Nil stays nil in a private chat (the name would tell who reacted, which the user can
/// hide) and in a chat whose message previews are off (its messages have no title either).
func ggReactionNotificationTitle(serverTitle: String?, chat: Peer?, showsPreviews: Bool) -> String? {
    if let serverTitle, !serverTitle.isEmpty {
        return serverTitle
    }
    guard showsPreviews, let chat, chat is TelegramGroup || chat is TelegramChannel else {
        return serverTitle
    }
    let title = chat.debugDisplayTitle
    return title.isEmpty ? serverTitle : title
}
