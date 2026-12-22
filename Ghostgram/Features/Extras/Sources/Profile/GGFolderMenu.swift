import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import ContextUI
import AppBundle
import UndoUI
import ChatListUI
import GGHooks

/// «Папки» in the profile's «…» menu: the account's folders with a check at those the chat is in; a tap
/// adds the chat to the folder or removes it from it.
enum GGFolderMenu {
    private typealias FolderPeer = (peer: EnginePeer, state: GGFolderChatState)

    static func item(_ info: GGPeerInfoContext) -> ContextMenuItem? {
        let peer = info.chatPeer ?? info.peer
        guard self.isOffered(peer, accountPeerId: info.context.account.peerId) else {
            return nil
        }
        let context = info.context
        let strings = context.sharedContext.currentPresentationData.with({ $0 }).strings
        return .action(ContextMenuActionItem(text: strings.ChatListFolderSettings_Title, icon: { theme in
            return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Folder"), color: theme.contextMenu.primaryColor)
        }, action: { [weak controller = info.controller] c, _ in
            c?.pushItems(items: self.folderItems(context: context, peerId: peer.id, controller: controller) |> deliverOnMainQueue)
        }))
    }

    /// A folder never holds a secret chat of its own (its list goes by the user), a channel's direct
    /// messages or a chat the account is not in.
    private static func isOffered(_ peer: EnginePeer, accountPeerId: EnginePeer.Id) -> Bool {
        switch peer {
        case let .user(user):
            return !user.isDeleted && user.id != accountPeerId
        case let .legacyGroup(group):
            return group.membership == .Member
        case let .channel(channel):
            return channel.participationStatus == .member && !channel.isMonoForum
        case .secretChat, .community:
            return false
        }
    }

    private static func folderPeer(context: AccountContext, peerId: EnginePeer.Id) -> Signal<FolderPeer?, NoError> {
        return context.engine.data.get(
            TelegramEngine.EngineData.Item.Peer.Peer(id: peerId),
            TelegramEngine.EngineData.Item.Messages.ChatListGroup(id: peerId),
            TelegramEngine.EngineData.Item.Peer.IsContact(id: peerId),
            TelegramEngine.EngineData.Item.Peer.NotificationSettings(id: peerId),
            TelegramEngine.EngineData.Item.NotificationSettings.Global(),
            TelegramEngine.EngineData.Item.Messages.PeerReadCounters(id: peerId)
        )
        |> map { peer, group, isContact, notificationSettings, globalSettings, readCounters -> FolderPeer? in
            guard let peer else {
                return nil
            }
            let isMuted = self.isMuted(peer, settings: notificationSettings, globalSettings: globalSettings)
            return (peer, GGFolderChatState(group: group, isMuted: isMuted, isUnread: readCounters.isUnread, isContact: isContact))
        }
    }

    private static func isMuted(_ peer: EnginePeer, settings: EnginePeer.NotificationSettings, globalSettings: EngineGlobalNotificationSettings) -> Bool {
        switch settings.muteState {
        case let .muted(until):
            return until >= Int32(CFAbsoluteTimeGetCurrent() + NSTimeIntervalSince1970)
        case .unmuted:
            return false
        case .default:
            switch peer {
            case .user:
                return !globalSettings.privateChats.enabled
            case .legacyGroup:
                return !globalSettings.groupChats.enabled
            case let .channel(channel):
                if case .broadcast = channel.info {
                    return !globalSettings.channels.enabled
                }
                return !globalSettings.groupChats.enabled
            case .secretChat, .community:
                return false
            }
        }
    }

    private static func folderItems(context: AccountContext, peerId: EnginePeer.Id, controller: ViewController?) -> Signal<ContextController.Items, NoError> {
        // A locked secret folder stays out of the list (GGChatListHooks.folders).
        return combineLatest(
            ggChatListFolders(context.engine.peers.updatedChatListFilters(), context: context) |> take(1),
            self.folderPeer(context: context, peerId: peerId)
        )
        |> map { [weak controller] filters, folderPeer -> ContextController.Items in
            let strings = context.sharedContext.currentPresentationData.with({ $0 }).strings
            var items: [ContextMenuItem] = [
                .action(ContextMenuActionItem(text: strings.ChatList_Context_Back, icon: { theme in
                    return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Back"), color: theme.contextMenu.primaryColor)
                }, iconPosition: .left, action: { c, _ in
                    c?.popItems()
                })),
                .separator
            ]
            var hasFolders = false
            if let folderPeer {
                for filter in filters {
                    guard case let .filter(id, title, _, data) = filter else {
                        continue
                    }
                    hasFolders = true
                    items.append(self.folderItem(context: context, folderPeer: folderPeer, id: id, title: title, data: data, controller: controller))
                }
            }
            if !hasFolders {
                items.append(.action(ContextMenuActionItem(text: strings.ChatListFolderSettings_NewFolder, icon: { theme in
                    return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Folder"), color: theme.contextMenu.primaryColor)
                }, action: { [weak controller] _, f in
                    f(.dismissWithoutContent)
                    controller?.push(context.sharedContext.makeFilterSettingsController(context: context, modal: false, scrollToTags: false, dismissed: nil))
                })))
            }
            return ContextController.Items(content: .list(items), context: context)
        }
    }

    private static func folderItem(context: AccountContext, folderPeer: FolderPeer, id: Int32, title: ChatFolderTitle, data: ChatListFilterData, controller: ViewController?) -> ContextMenuItem {
        let accountPeerId = context.account.peerId
        let isIncluded = GGFolderMembership.contains(data, peer: folderPeer.peer, state: folderPeer.state, accountPeerId: accountPeerId)
        // The folder's only chat cannot leave it: such a folder is deleted, not emptied.
        let isLast = isIncluded && GGFolderMembership.toggled(data, peer: folderPeer.peer, state: folderPeer.state, accountPeerId: accountPeerId, wasIncluded: true, limit: Int.max) == .wouldBeEmpty
        var action: ((ContextControllerProtocol?, @escaping (ContextMenuActionResult) -> Void) -> Void)?
        if !isLast {
            action = { [weak controller] c, _ in
                c?.dismiss(completion: {
                    self.toggle(context: context, peerId: folderPeer.peer.id, folderId: id, wasIncluded: isIncluded, controller: controller)
                })
            }
        }
        return .action(ContextMenuActionItem(text: title.text, entities: title.entities, enableEntityAnimations: title.enableAnimations, textColor: isLast ? .disabled : .primary, icon: { _ in
            return nil
        }, additionalLeftIcon: { theme in
            // Despite its name, this icon is drawn at the row's right edge.
            return isIncluded ? self.checkIcon(color: theme.contextMenu.primaryColor.withMultipliedAlpha(isLast ? 0.4 : 1.0)) : nil
        }, action: action, accessibilityIsSelected: isIncluded))
    }

    /// The row leaves no room between a long title and its right icon, so the image has it.
    private static func checkIcon(color: UIColor) -> UIImage? {
        guard let image = generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Check"), color: color) else {
            return nil
        }
        let spacing: CGFloat = 8.0
        return generateImage(CGSize(width: image.size.width + spacing, height: image.size.height), rotatedContext: { size, context in
            context.clear(CGRect(origin: CGPoint(), size: size))
            UIGraphicsPushContext(context)
            image.draw(at: CGPoint(x: spacing, y: 0.0))
            UIGraphicsPopContext()
        })
    }

    private static func toggle(context: AccountContext, peerId: EnginePeer.Id, folderId: Int32, wasIncluded: Bool, controller: ViewController?) {
        let limits = context.engine.data.get(
            TelegramEngine.EngineData.Item.Peer.Peer(id: context.account.peerId),
            TelegramEngine.EngineData.Item.Configuration.UserLimits(isPremium: false),
            TelegramEngine.EngineData.Item.Configuration.UserLimits(isPremium: true)
        )
        let _ = (combineLatest(self.folderPeer(context: context, peerId: peerId), limits)
        |> mapToSignal { folderPeer, limits -> Signal<(EnginePeer, ChatFolderTitle, GGFolderChange)?, NoError> in
            guard let folderPeer else {
                return .single(nil)
            }
            let (accountPeer, regularLimits, premiumLimits) = limits
            let limit = Int((accountPeer?.isPremium ?? false) ? premiumLimits.maxFolderChatsCount : regularLimits.maxFolderChatsCount)
            let result = Atomic<(EnginePeer, ChatFolderTitle, GGFolderChange)?>(value: nil)
            return context.engine.peers.updateChatListFiltersInteractively { filters in
                var filters = filters
                guard let index = filters.firstIndex(where: { $0.id == folderId }), case let .filter(id, title, emoticon, data) = filters[index] else {
                    return filters
                }
                let change = GGFolderMembership.toggled(data, peer: folderPeer.peer, state: folderPeer.state, accountPeerId: context.account.peerId, wasIncluded: wasIncluded, limit: limit)
                let _ = result.swap((folderPeer.peer, title, change))
                if case let .updated(updatedData) = change {
                    filters[index] = .filter(id: id, title: title, emoticon: emoticon, data: updatedData)
                }
                return filters
            }
            |> map { _ in
                return result.with({ $0 })
            }
        }
        |> deliverOnMainQueue).startStandalone(next: { [weak controller] result in
            guard let (peer, title, change) = result, let controller else {
                return
            }
            switch change {
            case .updated:
                let presentationData = context.sharedContext.currentPresentationData.with({ $0 })
                let chatTitle = peer.displayTitle(strings: presentationData.strings, displayOrder: presentationData.nameDisplayOrder)
                let content: UndoOverlayContent = wasIncluded
                    ? .chatRemovedFromFolder(context: context, chatTitle: chatTitle, folderTitle: title.rawAttributedString)
                    : .chatAddedToFolder(context: context, chatTitle: chatTitle, folderTitle: title.rawAttributedString)
                controller.present(UndoOverlayController(presentationData: presentationData, content: content, elevatedLayout: false, animateInAsReplacement: false, action: { _ in
                    return false
                }), in: .current)
            case let .includeLimitReached(count), let .excludeLimitReached(count):
                self.presentLimit(context: context, count: count, controller: controller)
            case .unchanged, .wouldBeEmpty:
                break
            }
        })
    }

    private static func presentLimit(context: AccountContext, count: Int, controller: ViewController) {
        controller.push(context.sharedContext.makePremiumLimitController(context: context, subject: .chatsPerFolder, count: Int32(count), forceDark: false, cancel: {}, action: { [weak controller] in
            if !context.isPremium {
                controller?.push(context.sharedContext.makePremiumIntroController(context: context, source: .chatsPerFolder, forceDark: false, dismissed: nil))
            }
            return true
        }))
    }
}
