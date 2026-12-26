import Foundation
import XCTest
import SwiftSignalKit
@testable import Postbox

/// The merged operation log view (secret chat outgoing operations, synchronize-* queues) must always show the first
/// `limit` entries of the tag's merged index, as a freshly opened view would. Incremental replay used to trap in
/// `assertionFailure("self.entries.isEmpty == false for tag …")` after removes and re-indexed entries left its
/// remembered tail out of step with the table (crash on the Postbox queue in `ViewTracker.updateViews`).
final class PeerMergedOperationLogViewTests: XCTestCase {
    private var fixture: PostboxFixture!
    private let tag = PeerOperationLogTag(value: 7)
    private let peers = [MessageHistoryTableFixture.peerId(700), MessageHistoryTableFixture.peerId(701)]

    override func setUp() {
        super.setUp()
        self.fixture = PostboxFixture(name: "PeerMergedOperationLogViewTests")
    }

    override func tearDown() {
        self.fixture.close()
        self.fixture = nil
        super.tearDown()
    }

    private struct Row: Equatable, CustomStringConvertible {
        let peerId: PeerId
        let tagLocalIndex: Int32
        let mergedIndex: Int32
        let label: String

        var description: String { "\(self.peerId.id._internalGetInt64Value())/\(self.tagLocalIndex)@\(self.mergedIndex):\(self.label)" }
    }

    private func rows(_ view: PeerMergedOperationLogView) -> [Row] {
        return view.entries.map { entry in
            Row(peerId: entry.peerId, tagLocalIndex: entry.tagLocalIndex, mergedIndex: entry.mergedIndex, label: (entry.contents as? FixtureMedia)?.label ?? "?")
        }
    }

    private func contents(_ label: String) -> FixtureMedia {
        return FixtureMedia(id: MediaId(namespace: 0, id: 1), label: label)
    }

    /// What a view opened now shows.
    private func freshRows(limit: Int, filterByPeerId: PeerId? = nil) -> [Row] {
        let recorder = self.fixture.observe(self.fixture.postbox.mergedOperationLogView(tag: self.tag, filterByPeerId: filterByPeerId, limit: limit) |> take(1))
        return recorder.waitForValues(count: 1).first.map(self.rows) ?? []
    }

    /// Waits until the live view's latest value equals what a fresh view shows.
    private func assertLiveMatchesFresh(_ live: PostboxFixture.Recorder<PeerMergedOperationLogView>, limit: Int, filterByPeerId: PeerId? = nil, step: String, file: StaticString = #file, line: UInt = #line) {
        let expected = self.freshRows(limit: limit, filterByPeerId: filterByPeerId)
        let deadline = Date().addingTimeInterval(5.0)
        var actual = live.values.last.map(self.rows) ?? []
        while actual != expected && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
            actual = live.values.last.map(self.rows) ?? []
        }
        XCTAssertEqual(actual, expected, "after \(step)", file: file, line: line)
        XCTAssertEqual(actual.map(\.mergedIndex), actual.map(\.mergedIndex).sorted(), "unordered after \(step)", file: file, line: line)
    }

    func testRemovingTheTailThenAppendingInLaterTransactions() {
        let limit = 3
        self.fixture.transaction { transaction in
            for i in 0 ..< 4 {
                transaction.operationLogAddEntry(peerId: self.peers[0], tag: self.tag, tagLocalIndex: .automatic, tagMergedIndex: .automatic, contents: self.contents("a\(i)"))
            }
        }
        let live = self.fixture.observe(self.fixture.postbox.mergedOperationLogView(tag: self.tag, limit: limit))
        live.waitForValues(count: 1)

        // Remove everything but the head, the tail among it, then append twice.
        self.fixture.transaction { transaction in
            for index: Int32 in 1 ... 3 {
                let _ = transaction.operationLogRemoveEntry(peerId: self.peers[0], tag: self.tag, tagLocalIndex: index)
            }
        }
        self.assertLiveMatchesFresh(live, limit: limit, step: "removing the tail")
        self.fixture.transaction { transaction in
            transaction.operationLogAddEntry(peerId: self.peers[1], tag: self.tag, tagLocalIndex: .automatic, tagMergedIndex: .automatic, contents: self.contents("b0"))
        }
        self.assertLiveMatchesFresh(live, limit: limit, step: "first append")
        self.fixture.transaction { transaction in
            let _ = transaction.operationLogRemoveEntry(peerId: self.peers[0], tag: self.tag, tagLocalIndex: 0)
            transaction.operationLogAddEntry(peerId: self.peers[1], tag: self.tag, tagLocalIndex: .automatic, tagMergedIndex: .automatic, contents: self.contents("b1"))
        }
        self.assertLiveMatchesFresh(live, limit: limit, step: "remove head and append")
    }

    func testReindexingAnEntryMovesItToTheTail() {
        let limit = 2
        self.fixture.transaction { transaction in
            for i in 0 ..< 3 {
                transaction.operationLogAddEntry(peerId: self.peers[0], tag: self.tag, tagLocalIndex: .automatic, tagMergedIndex: .automatic, contents: self.contents("a\(i)"))
            }
        }
        let live = self.fixture.observe(self.fixture.postbox.mergedOperationLogView(tag: self.tag, limit: limit))
        live.waitForValues(count: 1)

        self.fixture.transaction { transaction in
            transaction.operationLogUpdateEntry(peerId: self.peers[0], tag: self.tag, tagLocalIndex: 0, { _ in
                PeerOperationLogEntryUpdate(mergedIndex: .newAutomatic, contents: .update(self.contents("a0'")))
            })
            transaction.operationLogUpdateEntry(peerId: self.peers[0], tag: self.tag, tagLocalIndex: 1, { _ in
                PeerOperationLogEntryUpdate(mergedIndex: .none, contents: .update(self.contents("a1'")))
            })
        }
        self.assertLiveMatchesFresh(live, limit: limit, step: "reindexing the head")
    }

    /// Random adds, removes, content updates, re-indexing and merged-index removal, several per transaction, over two
    /// peers: after every transaction each live view (unfiltered and per peer, at several limits) equals a fresh one.
    func testRandomOperationsKeepEveryViewEqualToAFreshOne() {
        var generator = SplitMix64(seed: 0x5eed_7149)
        let limits = [1, 2, 3, 5]
        var unfiltered: [(Int, PostboxFixture.Recorder<PeerMergedOperationLogView>)] = []
        var filtered: [(Int, PostboxFixture.Recorder<PeerMergedOperationLogView>)] = []
        for limit in limits {
            let live = self.fixture.observe(self.fixture.postbox.mergedOperationLogView(tag: self.tag, limit: limit))
            live.waitForValues(count: 1)
            unfiltered.append((limit, live))
        }
        let filteredLive = self.fixture.observe(self.fixture.postbox.mergedOperationLogView(tag: self.tag, filterByPeerId: self.peers[0], limit: 3))
        filteredLive.waitForValues(count: 1)
        filtered.append((3, filteredLive))

        var nextLabel = 0
        for step in 0 ..< 200 {
            let operationCount = Int(generator.next() % 4) + 1
            var plan: [(kind: UInt64, peer: PeerId, pick: UInt64)] = []
            for _ in 0 ..< operationCount {
                plan.append((generator.next() % 6, self.peers[Int(generator.next() % 2)], generator.next()))
            }
            var description: [String] = []
            self.fixture.transaction { transaction in
                for (kind, peer, pick) in plan {
                    var localIndices: [Int32] = []
                    transaction.operationLogEnumerateEntries(peerId: peer, tag: self.tag, { entry in
                        localIndices.append(entry.tagLocalIndex)
                        return true
                    })
                    let existing: Int32? = localIndices.isEmpty ? nil : localIndices[Int(pick % UInt64(localIndices.count))]
                    nextLabel += 1
                    let label = "c\(nextLabel)"
                    switch (kind, existing) {
                    case (0, _), (1, _), (_, nil):
                        transaction.operationLogAddEntry(peerId: peer, tag: self.tag, tagLocalIndex: .automatic, tagMergedIndex: .automatic, contents: self.contents(label))
                        description.append("add \(peer.id._internalGetInt64Value())")
                    case let (2, index?):
                        let _ = transaction.operationLogRemoveEntry(peerId: peer, tag: self.tag, tagLocalIndex: index)
                        description.append("remove \(peer.id._internalGetInt64Value())/\(index)")
                    case let (3, index?):
                        transaction.operationLogUpdateEntry(peerId: peer, tag: self.tag, tagLocalIndex: index, { _ in
                            PeerOperationLogEntryUpdate(mergedIndex: .none, contents: .update(self.contents(label)))
                        })
                        description.append("update \(peer.id._internalGetInt64Value())/\(index)")
                    case let (4, index?):
                        transaction.operationLogUpdateEntry(peerId: peer, tag: self.tag, tagLocalIndex: index, { _ in
                            PeerOperationLogEntryUpdate(mergedIndex: .newAutomatic, contents: .none)
                        })
                        description.append("reindex \(peer.id._internalGetInt64Value())/\(index)")
                    case let (_, index?):
                        transaction.operationLogUpdateEntry(peerId: peer, tag: self.tag, tagLocalIndex: index, { _ in
                            PeerOperationLogEntryUpdate(mergedIndex: .remove, contents: .none)
                        })
                        description.append("unmerge \(peer.id._internalGetInt64Value())/\(index)")
                    }
                }
            }
            let stepName = "step \(step): \(description.joined(separator: ", "))"
            for (limit, live) in unfiltered {
                self.assertLiveMatchesFresh(live, limit: limit, step: stepName)
            }
            for (limit, live) in filtered {
                self.assertLiveMatchesFresh(live, limit: limit, filterByPeerId: self.peers[0], step: stepName)
            }
        }
    }
}

private struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        self.state &+= 0x9e37_79b9_7f4a_7c15
        var z = self.state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
}
