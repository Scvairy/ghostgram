import Foundation
import SwiftSignalKit
import TelegramCore
import AccountContext
import GGCore
import GGHooks
import GGFeaturesShared

/// Search's «Recent» lists every chat that was opened, not only those found by search (upstream
/// records a chat only when it is tapped in the search results).
///
/// Chats of the secret folder are left out: their names must not show up outside the folder.
enum GGRecentChats {
    static func register() {
        GGChatScreenHooks.lifecycle.register({ event, screen in
            guard case .didAppear = event, !screen.isPreview, let peerId = GGRecentChats.peerId(of: screen.chatLocation) else {
                return
            }
            let context = screen.context
            if GGSecuritySharedSettings.secretFolderPeers.value(for: context.account.id.gg).contains(peerId.ggKey) {
                return
            }
            let _ = context.engine.peers.addRecentlySearchedPeer(peerId: peerId).startStandalone()
        })
    }

    /// A topic counts as its group; a post's comments and the parts of Saved Messages are not chats of their own.
    private static func peerId(of location: ChatLocation) -> EnginePeer.Id? {
        let peerId: EnginePeer.Id
        switch location {
        case let .peer(id):
            peerId = id
        case let .replyThread(thread):
            if !thread.isForumPost && !thread.isMonoforumPost {
                return nil
            }
            peerId = thread.peerId
        case .customChatContents:
            return nil
        }
        return peerId.isRepliesOrVerificationCodes ? nil : peerId
    }
}
