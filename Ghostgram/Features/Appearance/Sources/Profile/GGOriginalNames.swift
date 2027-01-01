import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import AccountContext
import GGCore
import GGHooks

/// «Оригинальное имя» (owner's request 2026-12-30): the name a contact gave themselves, when the contact is saved under
/// another one. Telegram tells it only outside the contact list (TelegramCore's `originalContactName`), so it is asked
/// once per opened profile (the core answers nothing for people who are not contacts), and the profile is laid out again when it is known.
final class GGOriginalNames {
    static let shared = GGOriginalNames()

    private struct Key: Hashable {
        let account: EnginePeer.Id
        let peer: EnginePeer.Id
    }

    private final class Entry {
        weak var controller: ViewController?
        var name: String?
        let disposable = MetaDisposable()

        init(controller: ViewController) {
            self.controller = controller
        }

        deinit {
            self.disposable.dispose()
        }
    }

    private var entries: [Key: Entry] = [:]

    private init() {
    }

    /// Asked on every layout of the profile (main thread): from memory, and starts the request the first time.
    func name(_ info: GGPeerInfoContext) -> String? {
        assert(Thread.isMainThread)
        guard case let .user(user) = info.peer, user.botInfo == nil, user.id != info.context.account.peerId, let controller = info.controller else {
            return nil
        }
        let key = Key(account: info.context.account.peerId, peer: user.id)
        if let entry = self.entries[key], entry.controller === controller {
            return OriginalContactName.shown(entry.name, firstName: user.firstName, lastName: user.lastName)
        }
        self.entries = self.entries.filter { $0.value.controller != nil }
        let entry = Entry(controller: controller)
        entry.name = self.entries[key]?.name
        self.entries[key] = entry
        entry.disposable.set((info.context.engine.peers.originalContactName(id: user.id)
        |> deliverOnMainQueue).start(next: { [weak entry] name in
            guard let entry, entry.name != name else {
                return
            }
            entry.name = name
            entry.controller?.requestLayout(transition: .immediate)
        }))
        return OriginalContactName.shown(entry.name, firstName: user.firstName, lastName: user.lastName)
    }
}
