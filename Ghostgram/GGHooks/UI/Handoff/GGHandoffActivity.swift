// Handoff with Timgram for Mac (me.scvairy.Timgram.macos), which publishes and accepts the same activity: the
// chat, forum topic or chat info open on one device is offered on the other. Both apps must be signed by one
// team, and the type is declared in NSUserActivityTypes of both (Telegram/BUILD here).

import Foundation
import Postbox
import TelegramCore

public enum GGHandoffActivity {
    public static let chatType = "me.scvairy.Timgram.chat"
    private static let peerIdKey = "peerId"
    private static let accountPeerIdKey = "accountPeerId"
    private static let threadIdKey = "threadId"
    private static let screenKey = "screen"
    private static let messageIdKey = "messageId"
    private static let messageTimestampKey = "messageTimestamp"

    public enum Screen: String {
        case chat
        case info
    }

    /// What is open: `screen` of the chat `peerId` (its forum topic `threadId`, if any) in the account of user
    /// `accountPeerId`; `message` = the lowest message on screen (a cloud message of `peerId`), nil = the chat's
    /// end. Its date lets the other device load the history around it when it doesn't have the message yet.
    public struct Target: Equatable {
        public let screen: Screen
        public let accountPeerId: PeerId
        public let peerId: PeerId
        public let threadId: Int64?
        public let message: MessageIndex?

        public init(screen: Screen, accountPeerId: PeerId, peerId: PeerId, threadId: Int64?, message: MessageIndex? = nil) {
            self.screen = screen
            self.accountPeerId = accountPeerId
            self.peerId = peerId
            self.threadId = threadId
            self.message = message
        }
    }

    public static func make(_ target: Target) -> NSUserActivity {
        let activity = NSUserActivity(activityType: chatType)
        var userInfo: [String: Any] = [
            peerIdKey: NSNumber(value: target.peerId.toInt64()),
            accountPeerIdKey: NSNumber(value: target.accountPeerId.toInt64()),
            screenKey: target.screen.rawValue
        ]
        if let threadId = target.threadId {
            userInfo[threadIdKey] = NSNumber(value: threadId)
        }
        set(target.message, in: &userInfo)
        activity.userInfo = userInfo
        activity.isEligibleForHandoff = true
        activity.isEligibleForSearch = false
        activity.isEligibleForPublicIndexing = false
        activity.isEligibleForPrediction = false
        return activity
    }

    /// What a Handoff activity names; nil for any other activity. No screen = the chat.
    public static func target(from activity: NSUserActivity) -> Target? {
        guard activity.activityType == chatType, let userInfo = activity.userInfo, let peerId = (userInfo[peerIdKey] as? NSNumber)?.int64Value, let accountPeerId = (userInfo[accountPeerIdKey] as? NSNumber)?.int64Value else {
            return nil
        }
        let screen = (userInfo[screenKey] as? String).flatMap(Screen.init(rawValue:)) ?? .chat
        var message: MessageIndex?
        if let id = (userInfo[messageIdKey] as? NSNumber)?.int32Value, let timestamp = (userInfo[messageTimestampKey] as? NSNumber)?.int32Value {
            message = MessageIndex(id: MessageId(peerId: PeerId(peerId), namespace: Namespaces.Message.Cloud, id: id), timestamp: timestamp)
        }
        return Target(screen: screen, accountPeerId: PeerId(accountPeerId), peerId: PeerId(peerId), threadId: (userInfo[threadIdKey] as? NSNumber)?.int64Value, message: message)
    }

    /// The offer carries `message` as the lowest one on screen. Call it from `userActivityWillSave`, so the
    /// other device gets the position at the moment it takes the offer.
    public static func update(_ activity: NSUserActivity, message: MessageIndex?) {
        var userInfo = activity.userInfo as? [String: Any] ?? [:]
        set(message, in: &userInfo)
        activity.userInfo = userInfo
    }

    private static func set(_ message: MessageIndex?, in userInfo: inout [String: Any]) {
        userInfo[messageIdKey] = message.map { NSNumber(value: $0.id.id) }
        userInfo[messageTimestampKey] = message.map { NSNumber(value: $0.timestamp) }
    }
}
