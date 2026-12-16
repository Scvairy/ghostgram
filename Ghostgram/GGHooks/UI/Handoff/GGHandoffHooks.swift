// Screens that can be handed off (GGHandoffActivity): the chat and chat info report their appearance here.
// Call sites: GGChatScreenHooks.lifecycle and PeerInfoScreen.swift.

import Foundation
import UIKit
import Postbox
import AccountContext
import GGCore

public struct GGHandoffScreen {
    public enum Kind {
        /// A chat screen; `isPreview` = a peek preview from the chat list.
        case chat(ChatLocation, isPreview: Bool)
        /// Chat info; `isOwn` = the user's own profile or the Settings tab.
        case info(peerId: PeerId, chatLocation: ChatLocation, isOwn: Bool)
    }

    public let context: AccountContext
    public let kind: Kind
    public weak var controller: UIViewController?
    /// True when appearing, false when leaving the screen.
    public let appeared: Bool
    /// A chat: the lowest message on screen now (a cloud message), nil = the chat's end. Main thread.
    public let lowestVisibleMessage: (() -> MessageIndex?)?

    public init(context: AccountContext, kind: Kind, controller: UIViewController?, appeared: Bool, lowestVisibleMessage: (() -> MessageIndex?)? = nil) {
        self.context = context
        self.kind = kind
        self.controller = controller
        self.appeared = appeared
        self.lowestVisibleMessage = lowestVisibleMessage
    }
}

public enum GGHandoffHooks {
    /// Observers of handoff-able screens appearing and disappearing. Main thread.
    public static let screen = GGHookPoint<(GGHandoffScreen) -> Void>("handoff.screen")

    public static func notify(_ screen: @autoclosure () -> GGHandoffScreen) {
        if GGHandoffHooks.screen.isEmpty {
            return
        }
        let value = screen()
        for handler in GGHandoffHooks.screen.handlers {
            handler(value)
        }
    }
}
