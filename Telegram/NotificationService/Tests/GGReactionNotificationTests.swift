import Foundation
import XCTest
import Postbox
import TelegramCore
@testable import NotificationServiceExtensionLib

/// A push about a reaction shows the reaction under the group's name, not the own message reacted to.
final class GGReactionNotificationTests: XCTestCase {
    private let group = TelegramGroup(id: PeerId(namespace: Namespaces.Peer.CloudGroup, id: PeerId.Id._internalFromInt64Value(1)), title: "Friends", photo: [], participantCount: 3, role: .member, membership: .Member, flags: [], defaultBannedRights: nil, migrationReference: nil, creationDate: 0, version: 0)

    func testPayload() {
        XCTAssertTrue(ggIsReactionPush(payload: ["loc-key": "CHAT_REACT_TEXT"]))
        XCTAssertTrue(ggIsReactionPush(payload: ["loc-key": "REACT_HIDDEN"]))
        XCTAssertTrue(ggIsReactionPush(payload: ["aps": ["react_emoji": "1"]]))
        XCTAssertFalse(ggIsReactionPush(payload: ["loc-key": "CHAT_MESSAGE_TEXT", "aps": ["category": "m"]]))
    }

    func testTitle() {
        XCTAssertEqual(ggReactionNotificationTitle(serverTitle: nil, chat: self.group, showsPreviews: true), "Friends")
        XCTAssertEqual(ggReactionNotificationTitle(serverTitle: "", chat: self.group, showsPreviews: true), "Friends")
        XCTAssertEqual(ggReactionNotificationTitle(serverTitle: "Server", chat: self.group, showsPreviews: true), "Server")
        XCTAssertNil(ggReactionNotificationTitle(serverTitle: nil, chat: self.group, showsPreviews: false))
        XCTAssertNil(ggReactionNotificationTitle(serverTitle: nil, chat: nil, showsPreviews: true))
    }

    private func message(peerId: PeerId, flags: StoreMessageFlags) -> Message {
        return Message(stableId: 1, stableVersion: 0, id: MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 1), globallyUniqueId: nil, groupingKey: nil, groupInfo: nil, threadId: nil, timestamp: 1_000_000, flags: MessageFlags(flags), tags: [], globalTags: [], localTags: [], customTags: [], forwardInfo: nil, author: nil, text: "", attributes: [], media: [], peers: SimpleDictionary(), associatedMessages: SimpleDictionary(), associatedMessageIds: [], associatedMedia: [:], associatedThreadInfo: nil, associatedStories: [:])
    }

    /// Such a push skips the read check, which would blank it: an own message counts as read.
    func testOwnMessageMeansReaction() {
        let account = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(7))
        XCTAssertTrue(ggIsReactionPush(markedInPayload: false, message: self.message(peerId: self.group.id, flags: []), accountPeerId: account))
        XCTAssertFalse(ggIsReactionPush(markedInPayload: false, message: self.message(peerId: self.group.id, flags: [.Incoming]), accountPeerId: account))
        XCTAssertTrue(ggIsReactionPush(markedInPayload: true, message: self.message(peerId: self.group.id, flags: [.Incoming]), accountPeerId: account))
        // A reminder in Saved Messages is an own message too.
        XCTAssertFalse(ggIsReactionPush(markedInPayload: false, message: self.message(peerId: account, flags: []), accountPeerId: account))
    }
}
