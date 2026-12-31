// Compiled into Display (filegroup //Ghostgram/GGHooks:DisplayHookSources). A minimized card that stands for a stack
// of screens rather than for one (chat tabs, GGChatTabs in TelegramUI): when it is maximized, NavigationController
// puts the screens it holds on the stack in its place.

import Foundation
import UIKit

public protocol GGMinimizedStack: AnyObject {
    /// The card has grown to the full screen and left the panel. The screens it takes the place of go to the panel as a
    /// card of their own; NavigationController then takes the returned ones off the stack. Empty = it opens over them.
    func ggMinimizeReplacedControllers(navigationController: NavigationController) -> [ViewController]
    /// Called next: the screens to put on the stack above `remainingControllers`, bottom first. Empty = the card opens
    /// them itself, later.
    func ggTakeRestoredControllers(navigationController: NavigationController, above remainingControllers: [UIViewController]) -> [ViewController]
}
