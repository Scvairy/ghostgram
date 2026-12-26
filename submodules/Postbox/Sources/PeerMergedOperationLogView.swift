import Foundation

final class MutablePeerMergedOperationLogView {
    let tag: PeerOperationLogTag
    let filterByPeerId: PeerId?
    var entries: [PeerMergedOperationLogEntry]
    var tailIndex: Int32?
    let limit: Int
    
    init(postbox: PostboxImpl, tag: PeerOperationLogTag, filterByPeerId: PeerId?, limit: Int) {
        self.tag = tag
        self.filterByPeerId = filterByPeerId
        if let filterByPeerId = self.filterByPeerId {
            self.entries = postbox.peerOperationLogTable.getMergedEntries(tag: tag, peerId: filterByPeerId, fromIndex: 0, limit: limit)
        } else {
            self.entries = postbox.peerOperationLogTable.getMergedEntries(tag: tag, fromIndex: 0, limit: limit)
        }
        self.tailIndex = postbox.peerMergedOperationLogIndexTable.tailIndex(tag: tag)
        self.limit = limit
    }
    
    func replay(postbox: PostboxImpl, operations: [PeerMergedOperationLogOperation]) -> Bool {
        var updated = false
        
        if let filterByPeerId = self.filterByPeerId {
            if operations.contains(where: { operation in
                switch operation {
                case let .append(entry):
                    if entry.tag == self.tag && entry.peerId == filterByPeerId {
                        return true
                    }
                case let .remove(tag, peerId, _):
                    if tag == self.tag && peerId == filterByPeerId {
                        return true
                    }
                case let .updateContents(entry):
                    if entry.tag == self.tag && entry.peerId == filterByPeerId {
                        return true
                    }
                }
                return false
            }) {
                self.entries = postbox.peerOperationLogTable.getMergedEntries(tag: tag, peerId: filterByPeerId, fromIndex: 0, limit: limit)
                updated = true
            }
        } else {
            // TIMGRAM: replay only ordered appends incrementally. A remove can expose
            // stale entries after another writer changed the tail. Reload the final
            // transaction snapshot once and never replay the rest of that batch twice.
            for operation in operations {
                switch operation {
                case let .append(entry):
                    guard entry.tag == self.tag else { continue }
                    if self.tailIndex.map({ entry.mergedIndex > $0 }) ?? self.entries.isEmpty {
                        self.tailIndex = entry.mergedIndex
                        if self.entries.count < self.limit {
                            self.entries.append(entry)
                            updated = true
                        }
                        continue
                    }
                case let .updateContents(entry):
                    guard entry.tag == self.tag else { continue }
                    if let index = self.entries.firstIndex(where: { $0.mergedIndex == entry.mergedIndex }),
                       self.entries[index].peerId == entry.peerId, self.entries[index].tagLocalIndex == entry.tagLocalIndex {
                        self.entries[index] = entry
                        updated = true
                        continue
                    }
                    if let last = self.entries.last, self.entries.count == self.limit, entry.mergedIndex > last.mergedIndex {
                        continue
                    }
                case let .remove(tag, _, _):
                    guard tag == self.tag else { continue }
                }
                self.entries = postbox.peerOperationLogTable.getMergedEntries(tag: self.tag, fromIndex: 0, limit: self.limit)
                self.tailIndex = postbox.peerMergedOperationLogIndexTable.tailIndex(tag: self.tag)
                return true
            }
        }
        
        return updated
    }
}

public final class PeerMergedOperationLogView {
    public let entries: [PeerMergedOperationLogEntry]
    
    init(_ view: MutablePeerMergedOperationLogView) {
       self.entries = view.entries
    }
}
