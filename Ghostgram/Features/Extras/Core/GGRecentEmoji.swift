import Emoji
import Postbox

// The local enqueue path already records emoji. Mirror it for sends replayed
// from other sessions, in the same account transaction as cloud stickers.
func ggRecordCloudEmoji(_ message: StoreMessage, accountPeerId: PeerId, transaction: Transaction) {
    guard message.authorId == accountPeerId, let index = message.index,
          index.id.namespace == Namespaces.Message.Cloud,
          !message.flags.contains(.CopyProtected), !message.text.isEmpty else { return }

    func record(_ id: RecentEmojiItemId, _ content: RecentEmojiItem.Content) {
        guard let entry = CodableEntry(RecentEmojiItem(content)) else { return }
        transaction.addOrMoveToFirstPositionOrderedItemListItem(
            collectionId: Namespaces.OrderedItemList.LocalRecentEmoji,
            item: OrderedItemListEntry(id: id.rawValue, contents: entry),
            removeTailIfCountExceeds: 20
        )
    }

    var seen = Set<String>()
    for emoji in message.text.emojis where emoji.isSingleEmoji && seen.insert(emoji).inserted {
        record(RecentEmojiItemId(emoji), .text(emoji))
    }
    for case let attribute as TextEntitiesMessageAttribute in message.attributes {
        for entity in attribute.entities {
            if case let .CustomEmoji(_, fileId) = entity.type {
                let id = MediaId(namespace: Namespaces.Media.CloudFile, id: fileId)
                if let file = transaction.getMedia(id) as? TelegramMediaFile {
                    record(RecentEmojiItemId(id), .file(file))
                }
            }
        }
    }
}
