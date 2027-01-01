// Chats where ghost mode keeps read receipts («Don't send read receipts»): their reads stay held (GGReopenReadHold),
// and the unread row and the read button read up to the newest message on screen, on the server too:
// the user asked for it.
import Foundation
import SwiftSignalKit
import Postbox
import TelegramCore
import AccountContext
import GGCore
import GGHooks
import GGFeaturesShared

enum GGGhostReads {
    static func isHidden(_ chat: ChatControllerImpl) -> Bool {
        guard let peerId = chat.chatLocation.peerId else {
            return false
        }
        return GGGhostPolicy.hides(.readReceipts, peerId: peerId, account: chat.context.account.id.gg)
    }

    /// Follows the switches and the exceptions of ghost mode.
    static func areHidden(_ chat: ChatControllerImpl) -> Signal<Bool, NoError> {
        guard let peerId = chat.chatLocation.peerId else {
            return .single(false)
        }
        let account = chat.context.account.id.gg
        return combineLatest(
            GGGhostSettings.isEnabled.signal(for: account),
            GGGhostSettings.hideReadReceipts.signal(for: account),
            GGGhostSettings.exceptions.signal(for: account),
            GGGhostSettings.exceptAllChannels.signal(for: account),
            GGGhostSettings.exceptAllGroups.signal(for: account),
            GGGhostSettings.exceptFolders.signal(for: account)
        )
        |> map { _ in
            return GGGhostPolicy.hides(.readReceipts, peerId: peerId, account: account)
        }
        |> distinctUntilChanged
    }

    /// Reads the chat or its topic up to `index`: on the device at once, and on the server. Until the server answers, the
    /// read is in the ledger of kept reads, so a failed request leaves it for «Read on server».
    static func read(_ chat: ChatControllerImpl, upTo index: MessageIndex, onScreen: [MessageIndex]) {
        let location = chat.chatLocation
        let holder = chat.chatLocationContextHolder
        chat.context.applyMaxReadIndex(for: location, contextHolder: holder, messageIndex: index)
        if index.id.namespace == Namespaces.Message.Cloud || index.id.peerId.namespace == Namespaces.Peer.SecretChat {
            GGGhostReads.readOnServer(account: chat.context.account, index: index, threadId: location.threadId)
        } else if let cloudIndex = onScreen.filter({ $0.id.namespace == Namespaces.Message.Cloud && $0 <= index }).max() {
            // The newest message is one the server doesn't know.
            chat.context.applyMaxReadIndex(for: location, contextHolder: holder, messageIndex: cloudIndex)
            GGGhostReads.readOnServer(account: chat.context.account, index: cloudIndex, threadId: location.threadId)
        }
    }

    private static func readOnServer(account: Account, index: MessageIndex, threadId: Int64?) {
        let peerId = index.id.peerId
        let maxId = index.id.id
        let accountId = account.id.gg
        let key = peerId.ggGhostReadKey(threadId: threadId)
        let _ = (account.postbox.transaction { transaction -> (Peer, Peer?)? in
            guard let peer = transaction.getPeer(peerId) else {
                return nil
            }
            return (peer, threadId.flatMap { peer.isMonoForum ? transaction.getPeer(PeerId($0)) : nil })
        }
        |> mapToSignal { peers -> Signal<Bool, NoError> in
            guard let (peer, subPeer) = peers else {
                return .single(false)
            }
            return GGExplicitReadRequests.readHistory(account: account, peer: peer, subPeer: subPeer, threadId: threadId, maxId: maxId, secretMaxDate: index.timestamp)
        }).start(next: { success in
            if !success {
                return
            }
            if peerId.namespace == Namespaces.Peer.SecretChat {
                GGGhostReadLedger.shared.noteServerReadSecret(account: accountId, key: key)
            } else {
                GGGhostReadLedger.shared.noteServerRead(account: accountId, key: key, maxId: maxId)
            }
        })
    }
}
