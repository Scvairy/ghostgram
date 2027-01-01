import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi

// GHOST: the name a contact gave themselves. For a contact the server answers every request with the name the account
// saved, so their own name is read where it does not depend on who asks: the public page of their username (its
// preview, over the account's own connection), else the name shown on their anonymous forwards.

public enum OriginalContactName {
    /// The name in the preview of a `t.me/<username>` page; nil for a page that is not a person's or that names nobody.
    public static func fromPage(type: String?, title: String?) -> String? {
        guard type == "telegram_user", let name = self.trimmed(title), !name.hasPrefix("Telegram: ") else {
            return nil
        }
        return name
    }

    /// `original` when it says something the shown name does not.
    public static func shown(_ original: String?, firstName: String?, lastName: String?) -> String? {
        guard let original = self.trimmed(original) else {
            return nil
        }
        let saved = [firstName, lastName].compactMap(self.trimmed).joined(separator: " ")
        return self.comparable(original) == self.comparable(saved) ? nil : original
    }

    private static func trimmed(_ text: String?) -> String? {
        guard let result = text?.trimmingCharacters(in: .whitespacesAndNewlines), !result.isEmpty else {
            return nil
        }
        return result
    }

    private static func comparable(_ text: String) -> String {
        return text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    fileprivate struct Key: Hashable {
        let accountPeerId: PeerId
        let peerId: PeerId
    }

    fileprivate struct Answer {
        let name: String?
        let time: Double

        func isFresh(now: Double) -> Bool {
            return now >= self.time && now - self.time < (self.name == nil ? 10.0 * 60.0 : 60.0 * 60.0)
        }
    }

    fileprivate static let limit = 300
    fileprivate static let answers = Atomic<[Key: Answer]>(value: [:])
}

/// The name a contact gave themselves; nil when it cannot be found out, and for anyone who is not a contact.
/// One value. Answers are kept in memory for an hour.
func _internal_originalContactName(account: Account, id: EnginePeer.Id) -> Signal<String?, NoError> {
    return account.postbox.transaction { transaction -> (TelegramUser, Api.InputUser)? in
        guard id != account.peerId, transaction.isPeerContact(peerId: id), let user = transaction.getPeer(id) as? TelegramUser, user.botInfo == nil, let inputUser = apiInputUser(user) else {
            return nil
        }
        return (user, inputUser)
    }
    |> mapToSignal { found -> Signal<String?, NoError> in
        guard let (user, inputUser) = found else {
            return .single(nil)
        }
        let key = OriginalContactName.Key(accountPeerId: account.peerId, peerId: id)
        if let answer = OriginalContactName.answers.with({ $0[key] }), answer.isFresh(now: CFAbsoluteTimeGetCurrent()) {
            return .single(answer.name)
        }
        let page = user.addressName.map { publicPageName(account: account, username: $0) } ?? .single(nil)
        return page
        |> mapToSignal { name -> Signal<String?, NoError> in
            return name.map { .single($0) } ?? forwardName(network: account.network, inputUser: inputUser)
        }
        |> beforeNext { name in
            let _ = OriginalContactName.answers.modify { answers in
                var answers = answers.count >= OriginalContactName.limit ? [:] : answers
                answers[key] = OriginalContactName.Answer(name: name, time: CFAbsoluteTimeGetCurrent())
                return answers
            }
        }
    }
}

private func publicPageName(account: Account, username: String) -> Signal<String?, NoError> {
    return webpagePreview(account: account, urls: ["https://t.me/\(username)"])
    |> mapToSignal { result -> Signal<String?, NoError> in
        guard case let .result(result) = result else {
            return .complete()
        }
        guard let result else {
            return .single(nil)
        }
        guard case let .Loaded(content) = result.webpage.content else {
            return .complete()
        }
        return .single(OriginalContactName.fromPage(type: content.type, title: content.title))
    }
    |> take(1)
    |> timeout(15.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(nil))
}

private func forwardName(network: Network, inputUser: Api.InputUser) -> Signal<String?, NoError> {
    return network.request(Api.functions.users.getFullUser(id: inputUser))
    |> map { result -> String? in
        guard case let .userFull(answer) = result, case let .userFull(user) = answer.fullUser else {
            return nil
        }
        return user.privateForwardName
    }
    |> `catch` { _ -> Signal<String?, NoError> in
        return .single(nil)
    }
}
