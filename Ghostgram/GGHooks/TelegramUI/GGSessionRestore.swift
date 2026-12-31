// Compiled into TelegramUI (filegroup //Ghostgram/GGHooks:TelegramUIHookSources). Session restore
// (GGSessionSettings): when the app is launched again soon after it stopped — an update installed over it, a
// crash, the system ending it in the background — it reopens what was on screen: the tab, the chat list's
// folder with the read chats it kept showing (GGChatListKeptReadPeers), and the chats, forum topics, topic lists
// and profiles pushed over the tabs, each chat at the message that was lowest on screen.
//
// An update kills the app without notice, so while the app is active the state on screen is compared with the
// saved one every few seconds, in memory, and written only when it changed; it is written again when the app
// leaves the foreground. `savedAt` is the time of that last write: the last change, or leaving the app. A launch
// later than the chosen lifetime after it starts as usual.
//
// A restore that crashes the app (a reopened chat that crashes on opening) must not do so on every launch: a mark
// is written before the screens are reopened and cleared a few seconds after they are; a launch that finds it
// skips the restore and drops the saved session.

import Foundation
import UIKit
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import AccountContext
import ChatListUI
import GGCore
import GGHooks

struct GGSessionSnapshot: Codable, Equatable {
    enum Screen: Codable, Equatable {
        /// A chat, or a forum topic (`threadId`); the lowest message on screen, nil = the chat's end.
        case chat(peerId: Int64, threadId: Int64?, messageId: Int32?, messageTimestamp: Int32?)
        /// A forum's topic list.
        case topics(peerId: Int64)
        /// A profile.
        case info(peerId: Int64)
    }

    /// A minimized chat (GGChatTabs): the screens it holds, bottom first, and the title its card shows until the
    /// chat's own is loaded.
    struct Tab: Codable, Equatable {
        var screens: [Screen]
        var title: String
        /// Its place among the tabs (GGTabOrder).
        var order: Int?
    }

    var accountPeerId: Int64
    /// "chats", "contacts", "calls", "settings"; nil = another tab (the selection is left as it is).
    var tab: String?
    /// The chat list's folder: 0 = all chats.
    var folderId: Int32
    var keptReadPeerIds: [Int64]
    var screens: [Screen]
    /// The minimized chats, oldest first; nil in a session saved before there were any.
    var tabs: [Tab]?
    /// The place among the tabs of the chat on screen, if it has been one.
    var currentOrder: Int?
}

enum GGSessionRestore {
    private static let snapshotKey = "gg.session.snapshot"
    private static let savedAtKey = "gg.session.savedAt"
    private static let restoreAttemptKey = "gg.session.restoreAttempt"
    private static let saveInterval: TimeInterval = 3.0
    /// How long a restore must survive after its screens are open before it counts as having worked.
    private static let restoreSurvivalTime: TimeInterval = 5.0

    private static weak var root: TelegramRootController?
    private static var timer: Foundation.Timer?
    private static var lastSaved: GGSessionSnapshot?
    private static var didRestore = false
    /// Saving waits until a launch's restore has pushed its screens, so a half-restored state never replaces it.
    private static var isRestoring = false
    /// «Сбросить состояние» on the app icon.
    private static let resetShortcutType = "ghostgram.session.reset"
    /// The launch was asked not to restore anything.
    private static var isRestoreCancelled = false

    static func register() {
        GGLifecycleHooks.rootControllersDidLoad.register({ context, navigationController in
            guard let root = navigationController as? TelegramRootController else {
                return
            }
            GGSessionRestore.root = root
            GGSessionRestore.restoreIfNeeded(context: context, root: root)
            GGSessionRestore.startSaving()
        }, order: 200)
        GGLifecycleHooks.applicationDidBecomeActive.register({
            GGSessionRestore.startSaving()
        }, order: 200)
        GGLifecycleHooks.applicationWillResignActive.register({
            GGSessionRestore.save(leavingApp: true)
            GGSessionRestore.stopSaving()
        }, order: 200)
        GGLifecycleHooks.applicationDidEnterBackground.register({
            GGSessionRestore.save(leavingApp: true)
        }, order: 200)
        GGSessionRestore.registerResetShortcut()
    }

    // MARK: Resetting

    /// The way out of a state that comes back with every launch: on a cold launch nothing is restored, in a running app
    /// the tabs and all screens above the chat list are closed.
    private static func registerResetShortcut() {
        GGAppShortcutHooks.items.register({ _ in
            return GGLocalization.shared.languageCodeSignal
            |> map { _ -> [GGAppShortcutItem] in
                return [GGAppShortcutItem(type: GGSessionRestore.resetShortcutType, title: GGStrings.Interface.Session.reset, subtitle: GGStrings.Interface.Session.resetInfo, systemImageName: "arrow.counterclockwise")]
            }
        }, order: 200)
        // Before there is an account, and so before the restore.
        GGAppShortcutHooks.willPerform.register({ type in
            if type == GGSessionRestore.resetShortcutType {
                GGSessionRestore.isRestoreCancelled = true
                GGSessionRestore.isRestoring = false
                GGSessionRestore.forgetSession()
            }
        }, order: 200)
        GGAppShortcutHooks.perform.register({ type, _ in
            if type != GGSessionRestore.resetShortcutType {
                return false
            }
            if let root = GGSessionRestore.root {
                GGChatTabs.closeAll(root: root)
                if let tabController = root.rootTabController, let index = tabController.controllers.firstIndex(where: { $0 === root.chatListController }) {
                    tabController.selectedIndex = index
                }
            }
            GGSessionRestore.forgetSession()
            return true
        }, order: 200)
    }

    private static func forgetSession() {
        let defaults = UserDefaults.standard
        for key in [GGSessionRestore.snapshotKey, GGSessionRestore.savedAtKey, GGSessionRestore.restoreAttemptKey] {
            defaults.removeObject(forKey: key)
        }
        GGSessionRestore.lastSaved = nil
    }

    // MARK: Saving

    private static func startSaving() {
        if GGSessionRestore.timer != nil {
            return
        }
        let timer = Foundation.Timer(timeInterval: GGSessionRestore.saveInterval, repeats: true) { _ in
            GGSessionRestore.save(leavingApp: false)
        }
        RunLoop.main.add(timer, forMode: .common)
        GGSessionRestore.timer = timer
    }

    private static func stopSaving() {
        GGSessionRestore.timer?.invalidate()
        GGSessionRestore.timer = nil
    }

    /// Writes the state when it differs from the last one written; `leavingApp` also when it doesn't, to note
    /// when the app stopped being used.
    private static func save(leavingApp: Bool) {
        let defaults = UserDefaults.standard
        guard GGSessionSettings.restore.value else {
            if GGSessionRestore.lastSaved != nil || defaults.object(forKey: GGSessionRestore.snapshotKey) != nil {
                defaults.removeObject(forKey: GGSessionRestore.snapshotKey)
                defaults.removeObject(forKey: GGSessionRestore.savedAtKey)
                GGSessionRestore.lastSaved = nil
            }
            return
        }
        if GGSessionRestore.isRestoring {
            return
        }
        guard let root = GGSessionRestore.root, let snapshot = GGSessionRestore.capture(root: root) else {
            return
        }
        if snapshot != GGSessionRestore.lastSaved {
            guard let data = try? JSONEncoder().encode(snapshot) else {
                return
            }
            defaults.set(data, forKey: GGSessionRestore.snapshotKey)
            GGSessionRestore.lastSaved = snapshot
        } else if !leavingApp {
            return
        }
        defaults.set(Date().timeIntervalSince1970, forKey: GGSessionRestore.savedAtKey)
    }

    private static func capture(root: TelegramRootController) -> GGSessionSnapshot? {
        guard let context = root.chatListController?.context else {
            return nil
        }
        var tab: String?
        if let current = root.rootTabController?.currentController {
            if current === root.chatListController {
                tab = "chats"
            } else if current === root.contactsController {
                tab = "contacts"
            } else if current === root.callListController {
                tab = "calls"
            } else if current === root.accountSettingsController {
                tab = "settings"
            }
        }

        var folderId: Int32 = 0
        var keptReadPeerIds: [Int64] = []
        if let chatList = root.chatListController, let container = GGSessionRestore.containerNode(of: chatList) {
            if case let .filter(id) = container.currentItemFilter {
                folderId = id
                keptReadPeerIds = container.currentItemNode.ggKeptReadPeerIds.map { $0.toInt64() }.sorted()
            }
        }

        var screens: [GGSessionSnapshot.Screen] = []
        for controller in root.viewControllers.dropFirst() {
            if let screen = GGSessionRestore.screen(of: controller) {
                screens.append(screen)
            }
        }

        return GGSessionSnapshot(accountPeerId: context.account.peerId.toInt64(), tab: tab, folderId: folderId, keptReadPeerIds: keptReadPeerIds, screens: screens, tabs: GGChatTabs.savedTabs(root: root), currentOrder: GGChatTabs.currentOrder(root: root))
    }

    /// How to reopen a screen; nil = it can't be.
    static func screen(of controller: UIViewController) -> GGSessionSnapshot.Screen? {
        if let chat = controller as? ChatControllerImpl {
            return GGSessionRestore.chatScreen(chat)
        } else if let chatList = controller as? ChatListController {
            if case let .forum(peerId) = chatList.location {
                return .topics(peerId: peerId.toInt64())
            }
        } else if let info = controller as? PeerInfoScreen {
            if case .peer = info.chatLocation {
                return .info(peerId: info.peerId.toInt64())
            }
        }
        return nil
    }

    private static func chatScreen(_ controller: ChatControllerImpl) -> GGSessionSnapshot.Screen? {
        let peerId: PeerId
        var threadId: Int64?
        switch controller.chatLocation {
        case let .peer(id):
            peerId = id
        case let .replyThread(message):
            if !message.isForumPost {
                return nil
            }
            peerId = message.peerId
            threadId = message.threadId
        default:
            return nil
        }
        var message: MessageIndex?
        if let index = controller.chatDisplayNode.historyNode.immediateScrollState()?.messageIndex, index.id.namespace == Namespaces.Message.Cloud, index.id.peerId == peerId {
            message = index
        }
        return .chat(peerId: peerId.toInt64(), threadId: threadId, messageId: message?.id.id, messageTimestamp: message?.timestamp)
    }

    private static func containerNode(of controller: ChatListController) -> ChatListContainerNode? {
        guard controller.isNodeLoaded, let subnodes = controller.displayNode.subnodes else {
            return nil
        }
        for subnode in subnodes {
            if let container = subnode as? ChatListContainerNode {
                return container
            }
        }
        return nil
    }

    // MARK: Restoring

    private static func restoreIfNeeded(context: AccountContext, root: TelegramRootController) {
        if GGSessionRestore.didRestore {
            return
        }
        GGSessionRestore.didRestore = true
        if GGSessionRestore.isRestoreCancelled {
            return
        }
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: GGSessionRestore.restoreAttemptKey) {
            // The last launch's restore didn't survive: start as usual, and forget the session that brought it down.
            defaults.removeObject(forKey: GGSessionRestore.restoreAttemptKey)
            defaults.removeObject(forKey: GGSessionRestore.snapshotKey)
            defaults.removeObject(forKey: GGSessionRestore.savedAtKey)
            return
        }
        guard GGSessionSettings.restore.value, let data = defaults.data(forKey: GGSessionRestore.snapshotKey), let snapshot = try? JSONDecoder().decode(GGSessionSnapshot.self, from: data) else {
            return
        }
        let age = Date().timeIntervalSince1970 - defaults.double(forKey: GGSessionRestore.savedAtKey)
        guard age >= 0.0, age <= GGSessionSettings.lifetimeSeconds, snapshot.accountPeerId == context.account.peerId.toInt64() else {
            return
        }
        GGSessionRestore.lastSaved = snapshot
        GGSessionRestore.isRestoring = true
        defaults.set(true, forKey: GGSessionRestore.restoreAttemptKey)
        // After «Open the Last Folder» (0.1 s): the tab bar and the chat list's folders are set up by then.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            GGSessionRestore.apply(snapshot, context: context, root: root)
        }
    }

    private static func apply(_ snapshot: GGSessionSnapshot, context: AccountContext, root: TelegramRootController) {
        if GGSessionRestore.isRestoreCancelled {
            return
        }
        if let tab = snapshot.tab, let tabController = root.rootTabController {
            let controller: ViewController?
            switch tab {
            case "chats":
                controller = root.chatListController
            case "contacts":
                controller = root.contactsController
            case "calls":
                controller = root.callListController
            case "settings":
                controller = root.accountSettingsController
            default:
                controller = nil
            }
            if let controller, let index = tabController.controllers.firstIndex(where: { $0 === controller }) {
                tabController.selectedIndex = index
            }
        }

        if snapshot.folderId != 0, let chatList = root.chatListController {
            let keptReadPeerIds = Set(snapshot.keptReadPeerIds.map { PeerId($0) })
            chatList.navigateToFolder(folderId: snapshot.folderId, completion: {
                guard let container = GGSessionRestore.containerNode(of: chatList), case let .filter(id) = container.currentItemFilter, id == snapshot.folderId else {
                    return
                }
                container.currentItemNode.ggRestoreKeptReadChats(keptReadPeerIds)
            })
        }

        GGChatTabs.restore(snapshot.tabs ?? [], context: context, root: root)

        // A launch that already opened something (a notification, a link) keeps it instead of the old screens.
        if root.viewControllers.count > 1 {
            GGSessionRestore.finishRestoring()
            return
        }
        GGSessionRestore.open(snapshot.screens[...], context: context, root: root, completion: { [weak root] in
            if let root, let order = snapshot.currentOrder {
                GGChatTabs.restoreCurrentOrder(order, root: root)
            }
            GGSessionRestore.finishRestoring()
        })
    }

    /// The restore's screens are open: saving resumes, and once they have stayed up for a few seconds the restore
    /// counts as having worked.
    private static func finishRestoring() {
        GGSessionRestore.isRestoring = false
        DispatchQueue.main.asyncAfter(deadline: .now() + GGSessionRestore.restoreSurvivalTime) {
            UserDefaults.standard.removeObject(forKey: GGSessionRestore.restoreAttemptKey)
        }
    }

    /// Pushes `screens` one after another, without animation. A screen whose peer is gone is skipped.
    static func open(_ screens: ArraySlice<GGSessionSnapshot.Screen>, context: AccountContext, root: TelegramRootController, completion: @escaping () -> Void) {
        guard let screen = screens.first else {
            completion()
            return
        }
        let rest = screens.dropFirst()
        let next: () -> Void = { [weak root] in
            guard let root else {
                completion()
                return
            }
            GGSessionRestore.open(rest, context: context, root: root, completion: completion)
        }
        let peerId: PeerId
        switch screen {
        case let .chat(id, _, _, _), let .topics(id), let .info(id):
            peerId = PeerId(id)
        }
        let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: peerId))
        |> deliverOnMainQueue).start(next: { [weak root] peer in
            guard let root, let peer else {
                next()
                return
            }
            switch screen {
            case let .chat(_, threadId, messageId, messageTimestamp):
                var subject: ChatControllerSubject?
                if let messageId, let messageTimestamp {
                    let message = MessageIndex(id: MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: messageId), timestamp: messageTimestamp)
                    ggSetChatOpeningAnchor(message)
                    subject = .message(id: .id(message.id), highlight: nil, timecode: nil, setupReply: false)
                }
                let chatLocation: NavigateToChatControllerParams.Location
                if let threadId {
                    chatLocation = .replyThread(ChatReplyThreadMessage(peerId: peerId, threadId: threadId, channelMessageId: nil, isChannelPost: false, isForumPost: true, isMonoforumPost: false, maxMessage: nil, maxReadIncomingMessageId: nil, maxReadOutgoingMessageId: nil, unreadCount: 0, initialFilledHoles: IndexSet(), initialAnchor: .automatic, isNotAvailable: false))
                } else {
                    chatLocation = .peer(peer)
                }
                var didContinue = false
                let continueOnce: () -> Void = {
                    if !didContinue {
                        didContinue = true
                        next()
                    }
                }
                context.sharedContext.navigateToChatController(NavigateToChatControllerParams(navigationController: root, context: context, chatLocation: chatLocation, subject: subject, keepStack: .always, useExisting: false, animated: false, completion: { _ in
                    continueOnce()
                }, forceOpenChat: true))
                // A chat that never reports being pushed doesn't hold up the screens above it.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: continueOnce)
            case .topics:
                let controller = context.sharedContext.makeChatListController(context: context, location: .forum(peerId: peerId), controlsHistoryPreload: false, hideNetworkActivityStatus: false, previewing: false, enableDebugActions: false, isSideList: false)
                root.pushViewController(controller, animated: false)
                next()
            case .info:
                Task { @MainActor in
                    if let controller = await context.sharedContext.makePeerInfoController(context: context, updatedPresentationData: nil, peer: peer, mode: .generic, avatarInitiallyExpanded: false, fromChat: false, requestsContext: nil) {
                        root.pushViewController(controller, animated: false)
                    }
                    next()
                }
            }
        })
    }
}
