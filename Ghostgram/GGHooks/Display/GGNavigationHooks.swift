// Compiled into Display (filegroup //Ghostgram/GGHooks:DisplayHookSources). A screen about to be pushed can be put on
// the stack in another way (chat tabs, GGChatTabs in TelegramUI).

import Foundation
import UIKit

public enum GGNavigationHooks {
    /// Set once by the app. (navigation controller, the screen, animated, completion); `true` = it was pushed already.
    public static var push: ((NavigationController, ViewController, Bool, @escaping () -> Void) -> Bool)?
    /// Set once by the app: the stack is about to change to these screens.
    public static var willSetViewControllers: ((NavigationController, [UIViewController]) -> Void)?

    /// Set once by the app: the minimized cards have no panel at the bottom and take no room there. Their list is opened
    /// by a gesture (chat tabs) or a mini app's minimize button.
    public static var hidesMinimizedPanel: (() -> Bool)?

    public static var isMinimizedPanelHidden: Bool {
        return GGNavigationHooks.hidesMinimizedPanel?() ?? false
    }

    public enum MinimizedListRequest {
        /// The card goes to its place in the list.
        case open
        /// The card follows the finger first. Closing the list without choosing a card brings its screen back.
        case interactive
    }

    /// Read by the container as a card is added to it.
    public private(set) static var minimizedListRequest: MinimizedListRequest?

    /// Set once by the app: the current screens become a tab and the chat list comes in their place.
    public static var showRootForNewTab: ((NavigationController) -> Void)?

    /// A card minimized in `f` opens the list, where there is no panel for it to go to.
    public static func openingMinimizedList(_ request: MinimizedListRequest, _ f: () -> Void) {
        GGNavigationHooks.minimizedListRequest = request
        f()
        GGNavigationHooks.minimizedListRequest = nil
    }
}
