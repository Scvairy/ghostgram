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

    private func quoteEmoji(_ body: String, _ text: String, _ alts: [String]) -> [String] {
        let string = text as NSString
        var location = 0
        let emoji = alts.enumerated().map { index, alt -> (range: Range<Int>, fileId: Int64) in
            let found = string.range(of: alt, options: .literal, range: NSRange(location: location, length: string.length - location))
            location = NSMaxRange(found)
            return (found.location ..< NSMaxRange(found), Int64(index + 1))
        }
        guard let quote = ggReactionQuoteRange(body: body, text: text) else {
            return []
        }
        return ggReactionQuoteEmoji(body: body, quote: quote, emoji: emoji).map { "\($0.fileId)@\($0.range.lowerBound)-\($0.range.upperBound)" }
    }

    /// The custom emoji of the message reacted to are found in the server's quote of it.
    func testQuoteEmoji() {
        XCTAssertEqual(self.quoteEmoji("❤ to your \"😘\"", "😘", ["😘"]), ["1@11-13"])
        // The reaction looks the same as the message: the quote is the later one.
        XCTAssertEqual(self.quoteEmoji("😘 to your \"😘\"", "😘", ["😘"]), ["1@12-14"])
        XCTAssertEqual(self.quoteEmoji("Ann: ❤ to your \"Hi 😘 and 🤩\"", "Hi 😘 and 🤩", ["😘", "🤩"]), ["1@19-21", "2@26-28"])
        XCTAssertEqual(self.quoteEmoji("❤ to your \"Hi 😘\"", "Hi\n😘", ["😘"]), ["1@14-16"])
    }

    func testQuoteEmojiInAShortenedText() {
        XCTAssertEqual(self.quoteEmoji("❤ to your \"Good 😘 morning…\"", "Good 😘 morning everyone 🤩", ["😘", "🤩"]), ["1@16-18"])
    }

    func testQuoteEmojiWithoutTheText() {
        XCTAssertEqual(self.quoteEmoji("New reaction to your message", "😘", ["😘"]), [])
        // The message was edited since.
        XCTAssertEqual(self.quoteEmoji("❤ to your \"Hello\"", "Good morning 😘", ["😘"]), [])
        XCTAssertEqual(self.quoteEmoji("❤️ to your photo", "❤", ["❤"]), [])
    }

    private func match(_ body: String, text: String, _ reactions: [MessageReaction.Reaction], _ alts: [Int64: String] = [:]) -> GGReactionMatch {
        return ggReactionMatch(body: body, quote: ggReactionQuoteRange(body: body, text: text), reactions: reactions, alts: alts)
    }

    func testCustomReactionInAPrivateChat() {
        XCTAssertEqual(self.match("😩 to your \"🐸\"", text: "🐸", [.custom(1)], [1: "😩"]), .custom(range: 0 ..< 2, fileId: 1))
        // A plain text, and a message that is not quoted.
        XCTAssertEqual(self.match("😩 to your \"Hello\"", text: "Hello", [.custom(1)], [1: "😩"]), .custom(range: 0 ..< 2, fileId: 1))
        XCTAssertEqual(self.match("😩 to your photo", text: "", [.custom(1)], [1: "😩"]), .custom(range: 0 ..< 2, fileId: 1))
        // Either side may have the variation selector.
        XCTAssertEqual(self.match("❤️ to your photo", text: "", [.custom(1)], [1: "❤"]), .custom(range: 0 ..< 2, fileId: 1))
        XCTAssertEqual(self.match("❤ to your photo", text: "", [.custom(1)], [1: "❤️"]), .custom(range: 0 ..< 1, fileId: 1))
    }

    func testCustomReactionInAGroup() {
        XCTAssertEqual(self.match("Ann 🌸: 😩 to your \"Hello\"", text: "Hello", [.custom(1)], [1: "😩"]), .custom(range: 8 ..< 10, fileId: 1))
        // The name has the same emoji: which one is the reaction is not known.
        XCTAssertEqual(self.match("Ann 😩: 😩 to your \"Hello\"", text: "Hello", [.custom(1)], [1: "😩"]), .plain)
    }

    /// The same plain emoji in the reaction and in the quote: each gets its own picture.
    func testReactionAndQuoteWithTheSameEmoji() {
        let body = "😩 to your \"😩\""
        XCTAssertEqual(self.match(body, text: "😩", [.custom(7)], [7: "😩"]), .custom(range: 0 ..< 2, fileId: 7))
        XCTAssertEqual(self.quoteEmoji(body, "😩", ["😩"]), ["1@12-14"])
    }

    func testReactionWithAShortenedQuote() {
        XCTAssertEqual(self.match("😩 to your \"Good 😩 morning…\"", text: "Good 😩 morning everyone", [.custom(1)], [1: "😩"]), .custom(range: 0 ..< 2, fileId: 1))
    }

    func testReactionThatIsNotTheOneInTheText() {
        XCTAssertEqual(self.match("❤ to your \"Hello\"", text: "Hello", [.custom(1)], [1: "😩"]), .unknown)
        XCTAssertEqual(self.match("😩 to your \"Hello\"", text: "Hello", [.custom(1)]), .unknown)
        XCTAssertEqual(self.match("😩 to your \"Hello\"", text: "Hello", []), .unknown)
        XCTAssertEqual(self.match("❤ to your \"Hello\"", text: "Hello", [.stars]), .unknown)
        // Only in the quote.
        XCTAssertEqual(self.match("New reaction to \"😩\"", text: "😩", [.custom(1)], [1: "😩"]), .unknown)
    }

    func testOrdinaryReactionStays() {
        XCTAssertEqual(self.match("❤ to your \"Hello\"", text: "Hello", [.builtin("❤️"), .custom(1)], [1: "❤"]), .plain)
        // Of several reactions, the one in the text.
        XCTAssertEqual(self.match("😩 to your \"Hello\"", text: "Hello", [.builtin("❤"), .custom(2), .custom(1)], [1: "😩", 2: "🔥"]), .custom(range: 0 ..< 2, fileId: 1))
    }

    func testReactionCandidates() {
        let friend = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(5))
        let other = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(6))
        func item(_ value: MessageReaction.Reaction, _ peerId: PeerId, _ timestamp: Int32, isMy: Bool = false) -> ReactionsMessageAttribute.RecentPeer {
            return ReactionsMessageAttribute.RecentPeer(value: value, isLarge: false, isUnseen: false, isMy: isMy, peerId: peerId, timestamp: timestamp)
        }
        let items = [item(.custom(1), friend, 100), item(.custom(2), other, 300), item(.custom(3), friend, 200), item(.custom(4), other, 400, isMy: true)]
        XCTAssertEqual(ggReactionCandidates(items, onlyFrom: nil, newerThan: nil), [.custom(2), .custom(3), .custom(1)])
        XCTAssertEqual(ggReactionCandidates(items, onlyFrom: friend, newerThan: nil), [.custom(3), .custom(1)])
        XCTAssertEqual(ggReactionCandidates(items, onlyFrom: nil, newerThan: 250), [.custom(2)])
    }

    /// The log names the keys, never the values.
    func testPayloadShape() {
        XCTAssertEqual(ggPayloadShape(["msg_id": "12", "loc-args": ["Ann", "😩"], "aps": ["badge": 1, "alert": "Ann"]]), "aps{alert:string,badge:number},loc-args[2],msg_id:digits")
    }
}
