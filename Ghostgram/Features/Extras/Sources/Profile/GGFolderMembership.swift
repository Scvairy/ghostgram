import Foundation
import Postbox
import TelegramCore
import ChatListUI

/// What a folder's rules need to know about a chat besides the chat itself.
struct GGFolderChatState: Equatable {
    /// Nil: the chat is not in the chat list, so only a folder that names it can hold it.
    var group: EngineChatList.Group?
    var isMuted: Bool
    var isUnread: Bool
    var isContact: Bool
}

enum GGFolderChange: Equatable {
    case unchanged
    case updated(ChatListFilterData)
    case includeLimitReached(count: Int)
    case excludeLimitReached(count: Int)
    /// Telegram keeps no folder without chats and chat types.
    case wouldBeEmpty
}

/// Whether a chat is in a folder, and the folder's data with the chat added or removed: the same rules
/// as Timgram for Mac's folder submenu (`searchPeerFolderClickUpdate`).
enum GGFolderMembership {
    static func contains(_ data: ChatListFilterData, peer: EnginePeer, state: GGFolderChatState, accountPeerId: EnginePeer.Id) -> Bool {
        // The predicate answers false for a pinned chat: the list shows those separately.
        if data.includePeers.pinnedPeers.contains(peer.id) {
            return true
        }
        if data.includePeers.peers.contains(peer.id) {
            return true
        }
        guard let group = state.group else {
            return false
        }
        return chatListFilterPredicate(filter: data, accountPeerId: accountPeerId).includes(peer: peer._asPeer(), groupId: group._asGroup(), isRemovedFromTotalUnreadCount: state.isMuted, isUnread: state.isUnread, isContact: state.isContact, messageCounterResult: false)
    }

    /// `wasIncluded` is what the menu showed: if the folder changed since, nothing is done.
    static func toggled(_ data: ChatListFilterData, peer: EnginePeer, state: GGFolderChatState, accountPeerId: EnginePeer.Id, wasIncluded: Bool, limit: Int) -> GGFolderChange {
        guard self.contains(data, peer: peer, state: state, accountPeerId: accountPeerId) == wasIncluded else {
            return .unchanged
        }
        var updated = data
        if wasIncluded {
            let _ = updated.includePeers.removePeer(peer.id)
            // Still there by its type (all groups…): only an exception takes it out. A shared folder has none.
            if !updated.isShared && self.contains(updated, peer: peer, state: state, accountPeerId: accountPeerId) {
                if updated.excludePeers.count >= limit {
                    return .excludeLimitReached(count: updated.excludePeers.count)
                }
                let _ = updated.addExcludePeer(peerId: peer.id)
            }
            if updated.categories.isEmpty && updated.includePeers.peers.isEmpty {
                return .wouldBeEmpty
            }
        } else {
            updated.excludePeers.removeAll(where: { $0 == peer.id })
            // Lifting the exception may be enough; otherwise the folder names the chat.
            if !self.contains(updated, peer: peer, state: state, accountPeerId: accountPeerId) {
                if updated.includePeers.peers.count >= limit {
                    return .includeLimitReached(count: updated.includePeers.peers.count)
                }
                let _ = updated.addIncludePeer(peerId: peer.id)
            }
        }
        return .updated(updated)
    }
}
