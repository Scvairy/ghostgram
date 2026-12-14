// Compiled into TelegramUI (filegroup //Ghostgram/GGHooks:TelegramUIHookSources): the call-site helper of
// Handoff (GGHandoffActivity) in AppDelegate.

import Foundation
import SwiftSignalKit
import Postbox
import TelegramCore
import AccountContext
import GGHooks

/// GHOST hook target: `AppDelegate.handleUserActivity` — a chat handed off from Timgram for Mac opens in the
/// account it was open in there; nothing happens if that account is not signed in here. False = not a
/// Handoff chat.
func ggHandleHandoffActivity(_ activity: NSUserActivity, sharedContext: Signal<SharedApplicationContext, NoError>, open: @escaping (AccountRecordId, PeerId) -> Void) -> Bool {
    guard let chat = GGHandoffActivity.chat(from: activity) else {
        return false
    }
    let _ = (sharedContext
    |> take(1)
    |> mapToSignal { sharedApplicationContext in
        return sharedApplicationContext.sharedContext.activeAccountContexts
        |> take(1)
    }
    |> deliverOnMainQueue).start(next: { activeAccounts in
        if let context = activeAccounts.accounts.first(where: { $0.1.account.peerId == chat.accountPeerId })?.1 {
            open(context.account.id, chat.peerId)
        }
    })
    return true
}
