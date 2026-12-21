// swift_library GGExtrasHooks: UI points of the Swiftgram-parity features (W5-SG) that need
// AccountContext. Below every module that calls them (the chat selection panel, TelegramUI): only
// GGCore, TelegramCore, AccountContext, Display. Handlers are registered by GGExtras. An empty
// point = upstream.

import Foundation
import UIKit
import Display
import TelegramCore
import AccountContext
import GGCore

/// A button GGExtras puts on the chat's selection panel.
public enum GGExtrasSelectionAction {
    /// Forward the selected messages to «Избранное» without opening it.
    case saveToCloud
    /// Pick a chat and forward the selected messages there without the author's name.
    case forwardWithoutAuthor
}

/// A long-pressed link in a chat: what GGExtras may add to its menu.
public struct GGExtrasLinkContext {
    public let context: AccountContext
    public let url: String
    /// The message the link is in, when the menu was opened on one.
    public let messageId: EngineMessage.Id?
    /// The forum topic or thread of that message.
    public let threadId: Int64?
    /// Presents a controller over the chat (`in: .window(.root)`).
    public let present: (ViewController) -> Void

    public init(context: AccountContext, url: String, messageId: EngineMessage.Id? = nil, threadId: Int64? = nil, present: @escaping (ViewController) -> Void) {
        self.context = context
        self.url = url
        self.messageId = messageId
        self.threadId = threadId
        self.present = present
    }
}

/// One extra action of a link menu, drawn by the call site as a context menu item or an action sheet
/// button (both menus exist upstream).
public struct GGExtrasLinkAction {
    public let title: String
    /// Bundle image name of the context menu icon.
    public let iconName: String
    public let action: () -> Void

    public init(title: String, iconName: String, action: @escaping () -> Void) {
        self.title = title
        self.iconName = iconName
        self.action = action
    }
}

public enum GGExtrasUIHooks {
    /// Policy: perform a selection-panel action for these messages (main thread). `true` = handled.
    public static let selectionAction = GGHookPoint<(GGExtrasSelectionAction, AccountContext, [EngineMessage.Id]) -> Bool>("extras.selectionAction")

    /// Providers of extra actions for a long-pressed link (main thread).
    public static let linkActions = GGHookPoint<(GGExtrasLinkContext) -> [GGExtrasLinkAction]>("extras.linkActions")

    /// Policy: open an external link inside the app (SFSafariViewController) instead of Safari.
    /// `true` = handled. Main thread.
    public static let openInAppBrowser = GGHookPoint<(URL, AccountContext, NavigationController?) -> Bool>("extras.openInAppBrowser")

    /// GHOST hook target: ChatMessageSelectionInputPanelNode.
    public static func performSelectionAction(_ action: GGExtrasSelectionAction, context: AccountContext, messageIds: [EngineMessage.Id]) {
        for handler in GGExtrasUIHooks.selectionAction.handlers {
            if handler(action, context, messageIds) {
                return
            }
        }
    }

    /// GHOST hook target: ChatControllerOpenLinkContextMenu. Empty without handlers.
    public static func actions(forLink context: @autoclosure () -> GGExtrasLinkContext) -> [GGExtrasLinkAction] {
        if GGExtrasUIHooks.linkActions.isEmpty {
            return []
        }
        let value = context()
        var result: [GGExtrasLinkAction] = []
        for handler in GGExtrasUIHooks.linkActions.handlers {
            result.append(contentsOf: handler(value))
        }
        return result
    }

    /// Policy: open a short link (`vm.tiktok.com/…`, `instagram.com/share/…`) in its app once its redirect
    /// says which post it is. `true` = handled: the handler opens the app, or the link itself if that fails.
    /// Main thread.
    public static let shortAppLink = GGHookPoint<(URL, AccountContext) -> Bool>("extras.shortAppLink")

    /// GHOST hook target: OpenUrl, «Open in TikTok / Instagram» for a short link.
    public static func handledShortAppLink(_ url: URL, context: AccountContext) -> Bool {
        for handler in GGExtrasUIHooks.shortAppLink.handlers {
            if handler(url, context) {
                return true
            }
        }
        return false
    }

    /// GHOST hook target: OpenUrl, before the link leaves for an external browser.
    public static func handledInAppBrowser(_ url: URL, context: AccountContext, navigationController: NavigationController?) -> Bool {
        for handler in GGExtrasUIHooks.openInAppBrowser.handlers {
            if handler(url, context, navigationController) {
                return true
            }
        }
        return false
    }
}
