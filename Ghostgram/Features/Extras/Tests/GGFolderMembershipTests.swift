import XCTest
import Postbox
import TelegramCore
@testable import GGExtras

/// The folder submenu of a chat's info page: who is in a folder, and what a tap changes.
final class GGFolderMembershipTests: XCTestCase {
    private let accountPeerId = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: EnginePeer.Id.Id._internalFromInt64Value(1))
    private let state = GGFolderChatState(group: .root, isMuted: false, isUnread: false, isContact: false)

    private func group(_ id: Int64) -> EnginePeer {
        return .legacyGroup(TelegramGroup(id: EnginePeer.Id(namespace: Namespaces.Peer.CloudGroup, id: EnginePeer.Id.Id._internalFromInt64Value(id)), title: "Group", photo: [], participantCount: 2, role: .member, membership: .Member, flags: [], defaultBannedRights: nil, migrationReference: nil, creationDate: 0, version: 1))
    }

    private func folder(categories: ChatListFilterPeerCategories = [], isShared: Bool = false, include: [EnginePeer] = [], pinned: [EnginePeer] = [], exclude: [EnginePeer] = []) -> ChatListFilterData {
        var peers = ChatListFilterIncludePeers()
        for peer in include + pinned {
            let _ = peers.addPeer(peer.id)
        }
        for peer in pinned {
            let _ = peers.addPinnedPeer(peer.id)
        }
        return ChatListFilterData(isShared: isShared, hasSharedLinks: false, categories: categories, excludeMuted: false, excludeRead: false, excludeArchived: false, includePeers: peers, excludePeers: exclude.map(\.id), color: nil)
    }

    private func contains(_ data: ChatListFilterData, _ peer: EnginePeer, state: GGFolderChatState? = nil) -> Bool {
        return GGFolderMembership.contains(data, peer: peer, state: state ?? self.state, accountPeerId: self.accountPeerId)
    }

    private func toggled(_ data: ChatListFilterData, _ peer: EnginePeer, wasIncluded: Bool, limit: Int = 100) -> GGFolderChange {
        return GGFolderMembership.toggled(data, peer: peer, state: self.state, accountPeerId: self.accountPeerId, wasIncluded: wasIncluded, limit: limit)
    }

    func testMembershipByNamePinAndType() {
        let chat = self.group(10)
        XCTAssertFalse(self.contains(self.folder(include: [self.group(11)]), chat))
        XCTAssertTrue(self.contains(self.folder(include: [chat]), chat))
        XCTAssertTrue(self.contains(self.folder(pinned: [chat]), chat))
        XCTAssertTrue(self.contains(self.folder(categories: .groups), chat))
        XCTAssertFalse(self.contains(self.folder(categories: .groups, exclude: [chat]), chat))
        XCTAssertFalse(self.contains(self.folder(categories: .channels), chat))
        let absent = GGFolderChatState(group: nil, isMuted: false, isUnread: false, isContact: false)
        XCTAssertFalse(self.contains(self.folder(categories: .groups), chat, state: absent))
        XCTAssertTrue(self.contains(self.folder(include: [chat]), chat, state: absent))
    }

    func testAddingNamesTheChatOrLiftsItsException() {
        let chat = self.group(10), other = self.group(11)
        guard case let .updated(named) = self.toggled(self.folder(include: [other]), chat, wasIncluded: false) else {
            return XCTFail()
        }
        XCTAssertEqual(Set(named.includePeers.peers), Set([chat.id, other.id]))
        guard case let .updated(lifted) = self.toggled(self.folder(categories: .groups, exclude: [chat]), chat, wasIncluded: false) else {
            return XCTFail()
        }
        XCTAssertTrue(lifted.excludePeers.isEmpty && lifted.includePeers.peers.isEmpty)
        XCTAssertTrue(self.contains(lifted, chat))
    }

    func testRemovingUnpinsAndExcludesOnlyWhenTheTypeStillMatches() {
        let chat = self.group(10), other = self.group(11)
        guard case let .updated(plain) = self.toggled(self.folder(include: [other], pinned: [chat]), chat, wasIncluded: true) else {
            return XCTFail()
        }
        XCTAssertEqual(plain.includePeers.peers, [other.id])
        XCTAssertTrue(plain.includePeers.pinnedPeers.isEmpty && plain.excludePeers.isEmpty)
        guard case let .updated(typed) = self.toggled(self.folder(categories: .groups, include: [chat]), chat, wasIncluded: true) else {
            return XCTFail()
        }
        XCTAssertEqual(typed.excludePeers, [chat.id])
        XCTAssertFalse(self.contains(typed, chat))
        guard case let .updated(shared) = self.toggled(self.folder(isShared: true, include: [chat, other]), chat, wasIncluded: true) else {
            return XCTFail()
        }
        XCTAssertTrue(shared.excludePeers.isEmpty && shared.includePeers.peers == [other.id])
    }

    func testLastChatLimitsAndStaleMenu() {
        let chat = self.group(10), other = self.group(11)
        XCTAssertEqual(self.toggled(self.folder(include: [chat]), chat, wasIncluded: true), .wouldBeEmpty)
        XCTAssertEqual(self.toggled(self.folder(include: [other]), chat, wasIncluded: false, limit: 1), .includeLimitReached(count: 1))
        XCTAssertEqual(self.toggled(self.folder(categories: .groups, exclude: [other]), chat, wasIncluded: true, limit: 1), .excludeLimitReached(count: 1))
        XCTAssertEqual(self.toggled(self.folder(include: [chat, other]), chat, wasIncluded: false), .unchanged)
    }
}
