// Compiled into NotificationServiceExtensionLib (filegroup
// //Ghostgram/GGHooks:NotificationServiceHookSources). Pushes about a reaction to the account's own
// message: their `msg_id` is the message reacted to, not a new one.

import Foundation
import Postbox
import TelegramCore

/// Whether the payload is a push about a reaction (`REACT_*`, `CHAT_REACT_*`).
func ggIsReactionPush(payload: [String: Any]) -> Bool {
    if let locKey = payload["loc-key"] as? String, locKey.hasPrefix("REACT_") || locKey.hasPrefix("CHAT_REACT_") {
        return true
    }
    let aps = payload["aps"] as? [String: Any]
    return ["r", "react_emoji"].contains(where: { payload[$0] != nil || aps?[$0] != nil })
}

/// Whether the push is about a reaction to `message`. An own message is never announced as new, so a
/// push that names one is about a reaction even if the payload does not say so. Saved Messages is
/// left out: a reminder there is an own message.
func ggIsReactionPush(markedInPayload: Bool, message: Message, accountPeerId: PeerId) -> Bool {
    if markedInPayload {
        return true
    }
    return !message.flags.contains(.Incoming) && message.id.peerId != accountPeerId
}

/// The title of a push about a reaction: the server's, else the group's name, as a message from the
/// group has. Nil stays nil in a private chat (the name would tell who reacted, which the user can
/// hide) and in a chat whose message previews are off (its messages have no title either).
func ggReactionNotificationTitle(serverTitle: String?, chat: Peer?, showsPreviews: Bool) -> String? {
    if let serverTitle, !serverTitle.isEmpty {
        return serverTitle
    }
    guard showsPreviews, let chat, chat is TelegramGroup || chat is TelegramChannel else {
        return serverTitle
    }
    let title = chat.debugDisplayTitle
    return title.isEmpty ? serverTitle : title
}

/// Where the push's text, which is the server's, quotes the message reacted to (`❤ to your "Hi"`), UTF-16.
///
/// The quote is the last place in `body` that holds the whole text: the names and the reaction come before it. The
/// server cuts a long text short, so without the whole text its longest beginning counts, if it is long enough not
/// to be met by chance. Line breaks may come as spaces. Nil: not quoted (a photo, an edited message).
func ggReactionQuoteRange(body: String, text: String) -> Range<Int>? {
    func singleLine(_ string: String) -> NSString {
        return (string as NSString).replacingOccurrences(of: "\n", with: " ") as NSString
    }
    let bodyString = singleLine(body)
    let textString = singleLine(text)
    guard textString.length > 0 else {
        return nil
    }
    func find(_ length: Int) -> Range<Int>? {
        let found = bodyString.range(of: textString.substring(to: length), options: [.literal, .backwards])
        return found.location == NSNotFound ? nil : found.location ..< NSMaxRange(found)
    }
    if let quote = find(textString.length) {
        return quote
    }
    // A longer beginning is found only where a shorter one is: the longest is between `low` and `high`.
    var quote: Range<Int>?
    var low = 8
    var high = textString.length - 1
    while low <= high {
        let length = (low + high) / 2
        if let found = find(length) {
            quote = found
            low = length + 1
        } else {
            high = length - 1
        }
    }
    return quote
}

/// Where the message's custom emoji sit in the push's quote of it, each as its plain counterpart. `emoji` are their
/// ranges in the message's text (UTF-16). An emoji outside the quote is left out.
func ggReactionQuoteEmoji(body: String, quote: Range<Int>, emoji: [(range: Range<Int>, fileId: Int64)]) -> [(range: Range<Int>, fileId: Int64)] {
    let bodyString = body as NSString
    return emoji.compactMap { item in
        guard item.range.lowerBound >= 0, !item.range.isEmpty, item.range.upperBound <= quote.count else {
            return nil
        }
        let range = (quote.lowerBound + item.range.lowerBound) ..< (quote.lowerBound + item.range.upperBound)
        // Whole characters only: "❤" is not the beginning of "❤️".
        let nsRange = NSRange(location: range.lowerBound, length: range.count)
        guard bodyString.rangeOfComposedCharacterSequences(for: nsRange) == nsRange else {
            return nil
        }
        return (range, item.fileId)
    }
}

/// How long ago a reaction the app already has may have been left to be the one the push is about. An older one is
/// not trusted: another person may have left the same plain emoji as a different custom one.
let ggReactionFreshness: Int32 = 120

/// The reactions a push may be about, the newest first. `onlyFrom`: who reacted, known in a private chat.
func ggReactionCandidates(_ recentPeers: [ReactionsMessageAttribute.RecentPeer], onlyFrom: PeerId?, newerThan: Int32?) -> [MessageReaction.Reaction] {
    return recentPeers.filter { item in
        if item.isMy || (onlyFrom != nil && item.peerId != onlyFrom) {
            return false
        }
        if let newerThan {
            return (item.timestamp ?? 0) >= newerThan
        }
        return true
    }
    .sorted(by: { ($0.timestamp ?? 0) > ($1.timestamp ?? 0) })
    .map(\.value)
}

enum GGReactionMatch: Equatable {
    /// The push's reaction is this custom emoji, shown in the text as its plain counterpart.
    case custom(range: Range<Int>, fileId: Int64)
    /// The text is right as it is: an ordinary reaction, or an emoji that is met more than once.
    case plain
    /// None of the reactions is the one in the text.
    case unknown
}

/// Finds the push's reaction in its text. The newest of `reactions` whose emoji is in the text outside the quote is
/// the one. `alts`: the plain counterpart of each custom emoji, by file id; without it the emoji cannot be checked
/// and is passed over. The names in the text may have emoji too, so the emoji must be there exactly once.
func ggReactionMatch(body: String, quote: Range<Int>?, reactions: [MessageReaction.Reaction], alts: [Int64: String]) -> GGReactionMatch {
    // "❤" and "❤️" are one emoji: the variation selector only picks its look.
    func normalized(_ string: String) -> String {
        return String(String.UnicodeScalarView(string.unicodeScalars.filter { $0.value != 0xfe0f }))
    }
    var characters: [(range: Range<Int>, text: String)] = []
    let bodyString = body as NSString
    bodyString.enumerateSubstrings(in: NSRange(location: 0, length: bodyString.length), options: .byComposedCharacterSequences) { substring, range, _, _ in
        let range = range.location ..< NSMaxRange(range)
        if let substring, !(quote?.overlaps(range) ?? false) {
            characters.append((range, normalized(substring)))
        }
    }
    for reaction in reactions {
        let emoji: String
        var customFileId: Int64?
        switch reaction {
        case let .builtin(value):
            emoji = normalized(value)
        case let .custom(fileId):
            emoji = normalized(alts[fileId] ?? "")
            customFileId = fileId
        case .stars:
            continue
        }
        let found = emoji.isEmpty ? [] : characters.filter { $0.text == emoji }
        if let first = found.first {
            if let customFileId, found.count == 1 {
                return .custom(range: first.range, fileId: customFileId)
            }
            return .plain
        }
    }
    return .unknown
}

/// What a push about a reaction carries: the names of its keys and the kinds of their values, for the log.
func ggPayloadShape(_ payload: [String: Any]) -> String {
    return payload.keys.sorted().map { key in
        switch payload[key] {
        case let value as [String: Any]:
            return "\(key){\(ggPayloadShape(value))}"
        case let value as [Any]:
            return "\(key)[\(value.count)]"
        case let value as String:
            return "\(key):\(Int64(value) == nil ? "string" : "digits")"
        case is NSNumber:
            return "\(key):number"
        default:
            return "\(key):other"
        }
    }.joined(separator: ",")
}
