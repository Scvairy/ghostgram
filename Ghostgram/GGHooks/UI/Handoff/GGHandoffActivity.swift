// Handoff of the open chat with Timgram for Mac (me.scvairy.Timgram.macos), which publishes and accepts the
// same activity: the chat open on one device is offered on the other. Both apps must be signed by one team,
// and the type is declared in NSUserActivityTypes of both (Telegram/BUILD here).

import Foundation
import Postbox

public enum GGHandoffActivity {
    public static let chatType = "me.scvairy.Timgram.chat"
    private static let peerIdKey = "peerId"
    private static let accountPeerIdKey = "accountPeerId"

    /// The chat `peerId` open in the account of user `accountPeerId`.
    public static func makeChat(accountPeerId: PeerId, peerId: PeerId) -> NSUserActivity {
        let activity = NSUserActivity(activityType: chatType)
        activity.userInfo = [peerIdKey: NSNumber(value: peerId.toInt64()), accountPeerIdKey: NSNumber(value: accountPeerId.toInt64())]
        activity.requiredUserInfoKeys = [peerIdKey, accountPeerIdKey]
        activity.isEligibleForHandoff = true
        activity.isEligibleForSearch = false
        activity.isEligibleForPublicIndexing = false
        activity.isEligibleForPrediction = false
        return activity
    }

    /// The chat a Handoff activity names; nil for any other activity.
    public static func chat(from activity: NSUserActivity) -> (accountPeerId: PeerId, peerId: PeerId)? {
        guard activity.activityType == chatType, let peerId = (activity.userInfo?[peerIdKey] as? NSNumber)?.int64Value, let accountPeerId = (activity.userInfo?[accountPeerIdKey] as? NSNumber)?.int64Value else {
            return nil
        }
        return (PeerId(accountPeerId), PeerId(peerId))
    }
}
