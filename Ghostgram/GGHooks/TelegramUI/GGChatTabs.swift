// Compiled into TelegramUI (filegroup //Ghostgram/GGHooks:TelegramUIHookSources). Chat tabs
// (GGSessionSettings.chatTabs): a chat pulled down by its title becomes a card beside the minimized mini apps and web
// pages, together with the screens under it, and the chat list is left on screen.
//
// - The cards have no panel at the bottom (GGNavigationHooks.hidesMinimizedPanel; "the panel" below is their container).
//   Their list is a grid of previews (GGTabGridContainer). It opens with a swipe up on a chat's text field or a
//   channel's button, where the chat shrinks into the grid under the finger (GGTabListGesture), on the tab bar, or with
//   a mini app's minimize button.
// - The card is a GGChatTabController: a stand-in for the MinimizedContainer that holds the screens and shows a
//   picture of the top one. Maximized, it puts the screens back on the stack (GGMinimizedStack in Display).
// - A tab picked in the panel opens in place of the chat on screen, which goes to the panel as a tab itself.
// - Opening a chat that has a tab, from the list or a notification, brings its tab back instead of a second copy.
// - A chat opened from another one (a link, a forwarded message, a notification) takes a new tab: the one it was opened
//   from goes to the panel. So does a chat messages are forwarded to. Topics and comments stay on top of their chat.
// - A chat or a profile opened from a story takes the story's place, instead of a sheet above it.
// - The newest tabs keep their screens alive. An older one, or any on a memory warning, keeps only a description of
//   them (GGSessionSnapshot.Screen) and is reopened as after a relaunch, under its picture. Tabs also survive a
//   relaunch that way, within the lifetime of the session (GGSessionRestore).
// - Only where the navigation is one column: the split layout of a large screen has no minimized panel.

import Foundation
import UIKit
import ObjectiveC
import AsyncDisplayKit
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import TelegramPresentationData
import AccountContext
import LocalizedPeerData
import AvatarNode
import ChatListUI
import MinimizedContainer
import PeerSelectionController
import StoryContainerScreen
import TabBarUI
import ChatTextInputPanelNode
import AttachmentUI
import BrowserUI
import GGCore
import GGHooks
import GGFeaturesShared
import UndoUI

private var ggChatTabSettingKey: UInt8 = 0

private struct GGChatTabKey: Equatable {
    var peerId: PeerId
    var threadId: Int64?
}

// MARK: - The card

final class GGChatTabController: ViewController, MinimizableController, GGMinimizedStack {
    fileprivate private(set) var context: AccountContext
    /// The live screens, bottom first; empty while the tab is described by `screens`.
    fileprivate private(set) var controllers: [ViewController]
    fileprivate private(set) var screens: [GGSessionSnapshot.Screen]
    fileprivate let key: GGChatTabKey
    /// The chat's topic list is the tab's top screen.
    private let isTopicList: Bool
    fileprivate private(set) var titleText: String
    /// The chat, once it is loaded.
    fileprivate private(set) var peer: EnginePeer?

    /// The picture of the top screen. The panel moves it into its own views and back.
    private var contentView: UIView
    /// The height of the screen in the picture: less than the picture's own if the panel was there; nil = no real picture.
    private var pictureHeight: CGFloat?
    private var isProtected: Bool
    private var avatar: UIImage?
    private let infoDisposable = MetaDisposable()
    private let avatarDisposable = MetaDisposable()
    private var whenRestored: [() -> Void] = []
    /// The tab of the screens this one opens in place of.
    private var replacement: GGChatTabController?

    var isMinimized = false

    var isMinimizable: Bool {
        return true
    }

    var isFullscreen: Bool {
        return true
    }

    var minimizedIcon: UIImage? {
        return self.avatar
    }

    var isLive: Bool {
        return !self.controllers.isEmpty
    }

    /// nil: no screen of the stack is a chat or a topic list.
    init?(context: AccountContext, controllers: [ViewController], contentView: UIView, pictureHeight: CGFloat) {
        guard let (key, isTopicList) = GGChatTabController.key(of: controllers) else {
            return nil
        }
        self.context = context
        self.controllers = controllers
        self.screens = []
        self.key = key
        self.isTopicList = isTopicList
        self.titleText = ""
        self.contentView = contentView
        self.pictureHeight = pictureHeight
        self.isProtected = GGChatTabController.showsProtectedContent(controllers)

        super.init(navigationBarPresentationData: nil)

        self.updateInfo()
    }

    /// A tab of an earlier launch, or one opened in the background: with the picture of the chat's preview, if there is one.
    init?(context: AccountContext, tab: GGSessionSnapshot.Tab, size: CGSize, picture: (view: UIView, height: CGFloat)? = nil) {
        guard let (key, isTopicList) = GGChatTabController.key(of: tab.screens) else {
            return nil
        }
        self.context = context
        self.controllers = []
        self.screens = tab.screens
        self.key = key
        self.isTopicList = isTopicList
        self.titleText = tab.title
        self.contentView = picture?.view ?? GGChatTabController.placeholder(context: context, size: size)
        self.pictureHeight = picture?.height
        self.isProtected = false

        super.init(navigationBarPresentationData: nil)

        self.navigationItem.title = tab.title
        self.updateInfo()
    }

    required init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.infoDisposable.dispose()
        self.avatarDisposable.dispose()
    }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNode.frame = CGRect(origin: CGPoint(), size: self.contentView.bounds.size)
        self.contentView.frame = self.displayNode.bounds
        self.displayNode.view.addSubview(self.contentView)
        self.displayNodeDidLoad()
    }

    // MARK: What the tab holds

    fileprivate static func key(of controllers: [ViewController]) -> (GGChatTabKey, Bool)? {
        for controller in controllers.reversed() {
            if let chat = controller as? ChatControllerImpl, let peerId = chat.chatLocation.peerId {
                return (GGChatTabKey(peerId: peerId, threadId: chat.chatLocation.threadId), false)
            }
            if let chatList = controller as? ChatListController, case let .forum(peerId) = chatList.location {
                return (GGChatTabKey(peerId: peerId, threadId: nil), true)
            }
        }
        return nil
    }

    private static func key(of screens: [GGSessionSnapshot.Screen]) -> (GGChatTabKey, Bool)? {
        for screen in screens.reversed() {
            switch screen {
            case let .chat(peerId, threadId, _, _):
                return (GGChatTabKey(peerId: PeerId(peerId), threadId: threadId), false)
            case let .topics(peerId):
                return (GGChatTabKey(peerId: PeerId(peerId), threadId: nil), true)
            case .info:
                continue
            }
        }
        return nil
    }

    /// Navigating to this chat finds it in the tab's screens.
    func matches(_ location: NavigateToChatControllerParams.Location) -> Bool {
        if self.key != GGChatTabKey(peerId: location.peerId, threadId: location.asChatLocation.threadId) {
            return false
        }
        if self.isTopicList {
            return true
        }
        // The live chat may show a part of its history that navigation doesn't reuse.
        if let chat = self.controllers.last(where: { $0 is ChatControllerImpl }) as? ChatControllerImpl, chat.subject == .scheduledMessages {
            return false
        }
        return true
    }

    func holdsSameChat(as other: GGChatTabController) -> Bool {
        return self.key == other.key && self.isTopicList == other.isTopicList
    }

    func holdsSameChat(as controller: ViewController) -> Bool {
        guard let (key, isTopicList) = GGChatTabController.key(of: [controller]) else {
            return false
        }
        return self.key == key && self.isTopicList == isTopicList
    }

    /// The tab's screens as they would be reopened; nil = one of them can't be.
    func describedScreens() -> [GGSessionSnapshot.Screen]? {
        if !self.isLive {
            return self.screens
        }
        var result: [GGSessionSnapshot.Screen] = []
        for controller in self.controllers {
            if let chat = controller as? ChatControllerImpl {
                switch chat.subject {
                case nil, .message:
                    break
                default:
                    return nil
                }
            }
            guard let screen = GGSessionRestore.screen(of: controller) else {
                return nil
            }
            result.append(screen)
        }
        return result
    }

    /// Lets the screens go and keeps their description. `force`: also without the screens that can't be described.
    @discardableResult
    func releaseScreens(force: Bool) -> Bool {
        if !self.isLive {
            return true
        }
        if let screens = self.describedScreens() {
            self.screens = screens
        } else if force {
            let screens = self.controllers.compactMap { GGSessionRestore.screen(of: $0) }
            if GGChatTabController.key(of: screens) != nil {
                self.screens = screens
            } else {
                self.screens = [.chat(peerId: self.key.peerId.toInt64(), threadId: nil, messageId: nil, messageTimestamp: nil)]
            }
        } else {
            return false
        }
        self.controllers = []
        return true
    }

    /// The account's context was made anew (it was switched away from and back).
    func updateContext(_ context: AccountContext) {
        if self.context === context {
            return
        }
        self.releaseScreens(force: true)
        self.context = context
        self.updateInfo()
    }

    // MARK: Title and icon

    private func updateInfo() {
        let context = self.context
        let key = self.key
        let peerAndUnread = context.engine.data.subscribe(
            TelegramEngine.EngineData.Item.Peer.RenderedPeer(id: key.peerId),
            TelegramEngine.EngineData.Item.Messages.PeerUnreadCount(id: key.peerId)
        )
        let thread: Signal<MessageHistoryThreadData?, NoError>
        if let threadId = key.threadId {
            thread = context.engine.data.subscribe(TelegramEngine.EngineData.Item.Peer.ThreadData(id: key.peerId, threadId: threadId))
        } else {
            thread = .single(nil)
        }
        self.infoDisposable.set((combineLatest(queue: .mainQueue(), peerAndUnread, thread)
        |> deliverOnMainQueue).start(next: { [weak self] peerAndUnread, thread in
            guard let self, let peer = peerAndUnread.0?.chatMainPeer else {
                return
            }
            self.peer = peerAndUnread.0?.peer
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let title: String
            var unreadCount = 0
            if let thread {
                title = thread.info.title
                unreadCount = Int(thread.incomingUnreadCount)
            } else {
                if peer.id == context.account.peerId {
                    title = presentationData.strings.DialogList_SavedMessages
                } else {
                    title = peer.displayTitle(strings: presentationData.strings, displayOrder: presentationData.nameDisplayOrder)
                }
                if key.threadId == nil {
                    unreadCount = peerAndUnread.1
                }
            }
            self.titleText = title
            let text = unreadCount > 0 ? "\(title) · \(unreadCount)" : title
            if self.navigationItem.title != text {
                self.navigationItem.title = text
            }
        }))
        self.avatarDisposable.set((context.engine.data.get(TelegramEngine.EngineData.Item.Peer.RenderedPeer(id: key.peerId))
        |> mapToSignal { peer -> Signal<UIImage?, NoError> in
            guard let peer = peer?.chatMainPeer else {
                return .single(nil)
            }
            return peerAvatarCompleteImage(account: context.account, peer: peer, size: CGSize(width: 20.0, height: 20.0), font: avatarPlaceholderFont(size: 9.0))
        }
        |> deliverOnMainQueue).start(next: { [weak self] image in
            guard let self, let image else {
                return
            }
            self.avatar = image
        }))
    }

    // MARK: Picture

    /// A chat behind a passcode, a secret or a copy-protected one is not shown in the panel's cards.
    fileprivate static func showsProtectedContent(_ controllers: [ViewController]) -> Bool {
        for controller in controllers {
            guard let chat = controller as? ChatControllerImpl, let peerId = chat.chatLocation.peerId else {
                continue
            }
            if peerId.namespace == Namespaces.Peer.SecretChat || GGChatProtection.isProtected(account: chat.context.account.id.gg, peerId: peerId) {
                return true
            }
            if chat.presentationInterfaceState.copyProtectionEnabled || chat.presentationInterfaceState.myCopyProtectionEnabled {
                return true
            }
        }
        return false
    }

    private static func placeholder(context: AccountContext, size: CGSize) -> UIView {
        let view = UIView(frame: CGRect(origin: CGPoint(), size: size))
        view.backgroundColor = context.sharedContext.currentPresentationData.with { $0 }.theme.list.plainBackgroundColor
        return view
    }

    func makeContentSnapshotView() -> UIView? {
        if self.isProtected {
            self.isProtected = false
            self.pictureHeight = nil
            self.contentView.removeFromSuperview()
            self.contentView = GGChatTabController.placeholder(context: self.context, size: self.contentView.bounds.size)
        }
        return self.contentView
    }

    func shouldDismissImmediately() -> Bool {
        return true
    }

    // MARK: Maximizing

    func onRestored(_ f: @escaping () -> Void) {
        self.whenRestored.append(f)
    }

    /// Before the card grows: the screens it will cover are still as they are, so their picture is taken now.
    func prepareToReplace(root: TelegramRootController) {
        self.replacement = nil
        let segment = GGChatTabs.segment(root: root)
        guard GGSessionSettings.chatTabs.value, let top = segment.last, GGChatTabs.canMinimize(segment), let (contentView, pictureHeight) = GGChatTabs.makePicture(of: top, context: self.context, size: root.view.bounds.size) else {
            return
        }
        // nil: no chat among the screens (settings, a contact's profile). The tab then opens over them.
        guard let replacement = GGChatTabController(context: self.context, controllers: segment, contentView: contentView, pictureHeight: pictureHeight), !replacement.holdsSameChat(as: self) else {
            return
        }
        self.replacement = replacement
    }

    func ggMinimizeReplacedControllers(navigationController: NavigationController) -> [ViewController] {
        guard let replacement = self.replacement else {
            return []
        }
        self.replacement = nil
        guard let root = navigationController as? TelegramRootController else {
            return []
        }
        // Something else was opened or closed while the card was growing.
        let segment = GGChatTabs.segment(root: root)
        guard segment.count == replacement.controllers.count, zip(segment, replacement.controllers).allSatisfy({ $0 === $1 }) else {
            return []
        }
        GGChatTabs.minimize(replacement, root: root, topEdgeOffset: nil, velocity: nil, animated: false)
        return segment
    }

    func ggTakeRestoredControllers(navigationController: NavigationController, above remainingControllers: [UIViewController]) -> [ViewController] {
        let controllers = self.controllers
        self.controllers = []

        // The picture stays over the screens until they are drawn.
        let cover = self.contentView
        cover.removeFromSuperview()
        cover.layer.removeAllAnimations()
        cover.transform = .identity
        cover.frame = CGRect(origin: CGPoint(), size: cover.bounds.size)
        let coversScreen = cover.bounds.width == navigationController.view.bounds.width
        // Faded as one picture: otherwise its background shows through the half-transparent screen as a flash.
        cover.layer.allowsGroupOpacity = true
        // The panel may have come or gone since the picture was taken, and the screens' height with it. They are drawn
        // in the picture's height first, so that nothing moves as it fades, and only then take their own.
        var holdsHeight = false
        var strip: UIView?
        if coversScreen {
            if let pictureHeight = self.pictureHeight, navigationController.ggHoldContentHeight(pictureHeight) {
                holdsHeight = true
                if pictureHeight < cover.bounds.height {
                    // The part of the screen the picture's chat left to the panel.
                    let view = UIView(frame: CGRect(x: 0.0, y: pictureHeight, width: cover.bounds.width, height: cover.bounds.height - pictureHeight))
                    view.backgroundColor = cover.backgroundColor
                    navigationController.view.addSubview(view)
                    strip = view
                }
            }
            navigationController.view.addSubview(cover)
        }
        let didHoldHeight = holdsHeight
        let shownStrip = strip
        let removeCover: (Double) -> Void = { [weak navigationController] delay in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                UIView.animate(withDuration: 0.15, animations: {
                    cover.alpha = 0.0
                }, completion: { _ in
                    cover.removeFromSuperview()
                    let transition: ContainedViewLayoutTransition = .animated(duration: 0.4, curve: .spring)
                    if didHoldHeight {
                        navigationController?.ggReleaseContentHeight(transition: transition)
                    }
                    if let strip = shownStrip {
                        transition.updateFrame(view: strip, frame: strip.frame.offsetBy(dx: 0.0, dy: strip.frame.height), completion: { _ in
                            strip.removeFromSuperview()
                        })
                    }
                })
            }
        }
        let whenRestored = self.whenRestored
        self.whenRestored = []

        if !controllers.isEmpty {
            GGChatTabs.didRestore(bottomController: controllers[0], isOverOtherScreens: remainingControllers.count > 1, order: GGTabOrder.number(of: self))
            cover.isUserInteractionEnabled = false
            removeCover(0.1)
            DispatchQueue.main.async {
                for f in whenRestored {
                    f()
                }
            }
            return controllers
        }

        // The screens' description: they are opened one after another, as after a relaunch.
        let screens = self.screens
        let context = self.context
        let order = GGTabOrder.number(of: self)
        DispatchQueue.main.async {
            guard let root = navigationController as? TelegramRootController else {
                removeCover(0.0)
                return
            }
            let previousCount = root.viewControllers.count
            var isFinished = false
            let finish: () -> Void = {
                if !isFinished {
                    isFinished = true
                    removeCover(0.2)
                }
            }
            // A chat that asks for a passcode, or never opens, isn't kept behind the picture.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: finish)
            GGSessionRestore.open(screens[...], context: context, root: root, completion: {
                finish()
                if root.viewControllers.count > previousCount, let bottom = root.viewControllers[previousCount] as? ViewController {
                    GGChatTabs.didRestore(bottomController: bottom, isOverOtherScreens: previousCount > 1, order: order)
                }
                for f in whenRestored {
                    f()
                }
            })
        }
        return []
    }
}

// MARK: - Tabs

enum GGChatTabs {
    /// How many tabs keep their screens alive.
    private static let liveTabCount = 3
    /// The panel ignores a card that is maximized while another one is still moving.
    private static let transitionTime: TimeInterval = 0.6

    private static let tabs = NSHashTable<GGChatTabController>.weakObjects()
    /// The bottom screens of tabs opened over another chat: pulled down again, such a tab leaves that chat in place.
    private static let bottomControllers = NSHashTable<UIViewController>.weakObjects()
    private static var busyUntil: TimeInterval = 0.0

    static func register() {
        GGLifecycleHooks.rootControllersDidLoad.register({ context, navigationController in
            guard let root = navigationController as? TelegramRootController else {
                return
            }
            GGChatTabs.contextDidLoad(context, root: root)
            let sharedContext = context.sharedContext
            let settingDisposable = (GGSessionSettings.chatTabs.signal
            |> deliverOnMainQueue).start(next: { [weak root] _ in
                if let root {
                    GGChatTabs.updateContainer(root: root, sharedContext: sharedContext)
                }
            })
            objc_setAssociatedObject(root, &ggChatTabSettingKey, settingDisposable, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            // The root's view is not made ahead of time.
            DispatchQueue.main.async { [weak root] in
                if let root {
                    GGChatTabGesture.install(root: root, context: context)
                    GGTabListGesture.install(root: root, context: context)
                }
            }
        }, order: 150)
        GGChatListHooks.canOpenInBackground = { navigationController in
            return GGChatTabs.isEnabled && navigationController is TelegramRootController && GGChatTabs.isCompact(navigationController)
        }
        GGChatListHooks.openInBackground = { context, peerId, navigationController, menuView in
            if let root = navigationController as? TelegramRootController {
                GGChatTabs.openInBackground(peerId: peerId, context: context, root: root, menuView: menuView)
            }
        }
        GGNavigationHooks.hidesMinimizedPanel = {
            return GGSessionSettings.chatTabs.value
        }
        GGNavigationHooks.showRootForNewTab = { navigationController in
            if let root = navigationController as? TelegramRootController {
                GGChatTabs.showRootForNewTab(root)
            }
        }
        GGNavigationHooks.push = { navigationController, controller, animated, completion in
            guard let root = navigationController as? TelegramRootController else {
                return false
            }
            return GGChatTabs.push(controller, root: root, animated: animated, completion: completion)
        }
        GGNavigationHooks.willSetViewControllers = { navigationController, viewControllers in
            if let root = navigationController as? TelegramRootController {
                GGChatTabs.willInsertForwardTarget(viewControllers, root: root)
                GGChatTabs.keepOrder(viewControllers, root: root)
            }
        }
        // Ahead of the chat lock, which reopens the chat without asking the other handlers; a protected chat that comes
        // back from a tab is covered and asks for the passcode itself.
        GGChatScreenHooks.openChat.register({ params, proceed in
            return GGChatTabs.interceptOpenChat(params, proceed: proceed)
        }, order: -200)
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main, using: { _ in
            for tab in GGChatTabs.tabs.allObjects where tab.isMinimized {
                tab.releaseScreens(force: false)
            }
        })
    }

    static func currentTabs(root: NavigationController) -> [GGChatTabController] {
        return (root.minimizedContainer?.controllers ?? []).compactMap { $0 as? GGChatTabController }
    }

    /// Switching accounts makes a new context: screens of an old one would keep a stopped account alive.
    private static func contextDidLoad(_ context: AccountContext, root: TelegramRootController) {
        for tab in GGChatTabs.currentTabs(root: root) {
            tab.updateContext(context)
        }
        for tab in GGChatTabs.tabs.allObjects where tab.context !== context {
            tab.releaseScreens(force: true)
        }
    }

    // MARK: Minimizing

    /// The screens a tab of what is on screen would take: all above the tabs, or above the chat its tab was opened over.
    static func segment(root: NavigationController) -> [ViewController] {
        return GGChatTabs.segment(of: root.viewControllers)
    }

    private static func segment(of viewControllers: [UIViewController]) -> [ViewController] {
        let controllers = viewControllers.dropFirst().compactMap { $0 as? ViewController }
        guard controllers.count == viewControllers.count - 1 else {
            return []
        }
        if let index = controllers.lastIndex(where: { GGChatTabs.bottomControllers.contains($0) }) {
            return Array(controllers[index...])
        }
        return controllers
    }

    /// The kinds of screens that go to the panel, and not while a message is being recorded.
    static func canMinimize(_ segment: [ViewController]) -> Bool {
        return !segment.isEmpty && segment.allSatisfy { controller in
            if let chat = controller as? ChatControllerImpl {
                guard case .standard(.default) = chat.mode, chat.presentationInterfaceState.inputTextPanelState.mediaRecordingState == nil else {
                    return false
                }
            }
            switch controller.navigationPresentation {
            case .default, .master, .modalInLargeLayout:
                return true
            default:
                return false
            }
        }
    }

    /// The top screen as it looks now, and its height: the panel takes a part of the picture's.
    static func makePicture(of top: ViewController, context: AccountContext, size: CGSize, afterScreenUpdates: Bool = false) -> (UIView, CGFloat)? {
        guard top.isViewLoaded, let snapshotView = top.view.snapshotView(afterScreenUpdates: afterScreenUpdates) else {
            return nil
        }
        let contentView = UIView(frame: CGRect(origin: CGPoint(), size: size))
        contentView.backgroundColor = context.sharedContext.currentPresentationData.with { $0 }.theme.list.plainBackgroundColor
        snapshotView.frame = CGRect(origin: CGPoint(), size: top.view.bounds.size)
        contentView.addSubview(snapshotView)
        return (contentView, snapshotView.frame.height)
    }

    static func didRestore(bottomController: ViewController, isOverOtherScreens: Bool, order: Int?) {
        if let order {
            GGTabOrder.set(order, for: bottomController)
        }
        if isOverOtherScreens {
            GGChatTabs.bottomControllers.add(bottomController)
        } else {
            GGChatTabs.bottomControllers.remove(bottomController)
        }
    }

    static func minimize(_ tab: GGChatTabController, root: TelegramRootController, topEdgeOffset: CGFloat?, velocity: CGFloat?, animated: Bool) {
        // Its place in the grid, if its screens had one.
        if GGTabOrder.number(of: tab) == nil, let bottomController = tab.controllers.first, let order = GGTabOrder.number(of: bottomController) {
            GGTabOrder.set(order, for: tab)
        }
        for other in GGChatTabs.currentTabs(root: root) where other.holdsSameChat(as: tab) {
            if GGTabOrder.number(of: tab) == nil, let order = GGTabOrder.number(of: other) {
                GGTabOrder.set(order, for: tab)
            }
            root.minimizedContainer?.maximizeController(other, animated: false, completion: { _ in })
            other.isMinimized = false
        }
        GGChatTabs.tabs.add(tab)
        if animated {
            GGChatTabs.busyUntil = CACurrentMediaTime() + GGChatTabs.transitionTime
        }
        let sharedContext = tab.context.sharedContext
        root.minimizeViewController(tab, topEdgeOffset: topEdgeOffset, velocity: velocity, beforeMaximize: { [weak tab] navigationController, completion in
            if let root = navigationController as? TelegramRootController {
                tab?.prepareToReplace(root: root)
            }
            GGChatTabs.busyUntil = CACurrentMediaTime() + GGChatTabs.transitionTime
            completion()
        }, setupContainer: { current in
            return GGChatTabs.makeContainer(current, sharedContext: sharedContext)
        }, animated: animated)
        DispatchQueue.main.asyncAfter(deadline: .now() + GGChatTabs.transitionTime) { [weak root] in
            guard let root else {
                return
            }
            for tab in GGChatTabs.currentTabs(root: root).filter({ $0.isLive }).dropLast(GGChatTabs.liveTabCount) {
                tab.releaseScreens(force: false)
            }
        }
    }

    // MARK: The list

    /// A chat replaced by another one (the swipe to the next channel) goes on in the same tab, in its place in the grid.
    private static func keepOrder(_ viewControllers: [UIViewController], root: TelegramRootController) {
        let previous = root.viewControllers
        guard let bottomController = GGChatTabs.segment(root: root).first, let order = GGTabOrder.number(of: bottomController), let index = previous.firstIndex(where: { $0 === bottomController }), index < viewControllers.count else {
            return
        }
        let replacement = viewControllers[index]
        guard replacement is ChatControllerImpl, !previous.contains(where: { $0 === replacement }), !viewControllers.contains(where: { $0 === bottomController }), GGTabOrder.number(of: replacement) == nil else {
            return
        }
        GGTabOrder.set(order, for: replacement)
    }

    static var isBusy: Bool {
        return GGChatTabs.busyUntil > CACurrentMediaTime()
    }

    /// The list over the current screen.
    static func openList(root: TelegramRootController) {
        guard !GGChatTabs.isBusy, let container = root.minimizedContainer as? GGTabGridContainer else {
            return
        }
        GGChatTabs.busyUntil = CACurrentMediaTime() + GGChatTabs.transitionTime
        container.expand()
    }

    /// The chat on screen becomes a card that follows the finger to its place in the list; the container moves it.
    static func beginOpeningList(root: TelegramRootController, context: AccountContext) -> GGTabGridContainer? {
        let segment = GGChatTabs.segment(root: root)
        guard !GGChatTabs.isBusy, GGChatTabs.canMinimize(segment), let layout = root.validLayout, let top = segment.last, let (contentView, pictureHeight) = GGChatTabs.makePicture(of: top, context: context, size: root.view.bounds.size), let tab = GGChatTabController(context: context, controllers: segment, contentView: contentView, pictureHeight: pictureHeight) else {
            return nil
        }
        // Leaving the chat ends its held reads: they are held again if it comes back.
        let heldChats = segment.compactMap { $0 as? ChatControllerImpl }.filter { GGReopenReadHold.isHeld($0) }
        tab.onRestored {
            for chat in heldChats {
                GGReopenReadHold.hold(chat)
            }
        }
        root.setViewControllers(root.viewControllers.filter { controller in
            return !segment.contains(where: { $0 === controller })
        }, animated: false)
        GGNavigationHooks.openingMinimizedList(.interactive) {
            GGChatTabs.minimize(tab, root: root, topEdgeOffset: -layout.insets(options: [.statusBar]).top, velocity: nil, animated: true)
        }
        return root.minimizedContainer as? GGTabGridContainer
    }

    /// The list's «+»: the screens the list was opened over become a tab, and a chat is chosen from the chat list.
    private static func showRootForNewTab(_ root: TelegramRootController) {
        let segment = GGChatTabs.segment(root: root)
        if GGChatTabs.canMinimize(segment), let top = segment.last, let context = segment.compactMap({ ($0 as? ChatControllerImpl)?.context ?? ($0 as? ChatListController)?.context }).last, let (contentView, pictureHeight) = GGChatTabs.makePicture(of: top, context: context, size: root.view.bounds.size), let tab = GGChatTabController(context: context, controllers: segment, contentView: contentView, pictureHeight: pictureHeight) {
            GGChatTabs.minimize(tab, root: root, topEdgeOffset: nil, velocity: nil, animated: false)
        }
        if root.viewControllers.count > 1 {
            root.setViewControllers(Array(root.viewControllers.prefix(1)), animated: false)
        }
        if let rootTabController = root.rootTabController, let index = rootTabController.controllers.firstIndex(where: { $0 is ChatListController }) {
            rootTabController.selectedIndex = index
        }
    }

    /// Chat tabs were switched on or off: the cards move between the grid and Telegram's panel.
    private static func updateContainer(root: TelegramRootController, sharedContext: SharedAccountContext) {
        let entries: [GGMinimizedEntry]
        if let container = root.minimizedContainer as? GGTabGridContainer, !GGChatTabs.isEnabled {
            entries = container.ggEntries
        } else if let container = root.minimizedContainer as? MinimizedContainerImpl, GGChatTabs.isEnabled {
            entries = container.ggEntries
        } else {
            return
        }
        let container = GGChatTabs.makeContainer(nil, sharedContext: sharedContext)
        for entry in entries {
            root.minimizeViewController(entry.controller, beforeMaximize: entry.beforeMaximize, setupContainer: { _ in container }, animated: false)
        }
    }

    private static func makeContainer(_ current: MinimizedContainer?, sharedContext: SharedAccountContext) -> MinimizedContainer {
        return ggTabGridContainer(current, sharedContext: sharedContext) ?? (current as? MinimizedContainerImpl) ?? MinimizedContainerImpl(sharedContext: sharedContext)
    }

    // MARK: Opening

    private static func interceptOpenChat(_ params: NavigateToChatControllerParams, proceed: @escaping () -> Void) -> Bool {
        guard params !== GGChatTabs.newTabParams, let root = params.navigationController as? TelegramRootController else {
            return false
        }
        let story = root.viewControllers.first(where: { $0 is StoryContainerScreen })
        if !params.useExisting || params.chatController != nil || (params.pushController != nil && story == nil) {
            return false
        }
        guard let tab = GGChatTabs.currentTabs(root: root).last(where: { $0.context === params.context && $0.matches(params.chatLocation) }) else {
            return GGChatTabs.openInNewTab(params, root: root)
        }
        // Already open under the current screen: navigation finds that one.
        for case let chat as ChatControllerImpl in root.viewControllers {
            if chat.chatLocation.peerId == params.chatLocation.peerId && chat.chatLocation.threadId == params.chatLocation.asChatLocation.threadId {
                return false
            }
        }
        let open: () -> Void = { [weak root, weak tab] in
            guard let root, let tab, tab.isMinimized, GGChatTabs.currentTabs(root: root).contains(where: { $0 === tab }) else {
                // Closed or opened in the meantime.
                proceed()
                return
            }
            tab.onRestored(proceed)
            GGChatTabs.busyUntil = CACurrentMediaTime() + GGChatTabs.transitionTime
            // The panel is under the story.
            if let cover = GGChatTabs.leaveStory(root: root, pushing: nil) {
                GGChatTabs.removeCover(cover)
            }
            if GGChatTabs.isOpenedInNewTab(params.chatLocation, from: GGChatTabs.segment(root: root)) {
                tab.prepareToReplace(root: root)
            }
            root.maximizeViewController(tab, animated: true)
        }
        let delay = GGChatTabs.busyUntil - CACurrentMediaTime()
        if delay > 0.0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: open)
        } else {
            open()
        }
        return true
    }

    // MARK: New tabs

    static var isEnabled: Bool {
        return GGSessionSettings.chatTabs.value
    }

    /// Asked for a new tab already: the chat only has to be pushed.
    private static weak var newTabParams: NavigateToChatControllerParams?
    private static var isPushing = false

    /// A chat opened over the screens of another chat. Topics and comments belong to the chat they are opened from.
    private static func isOpenedInNewTab(peerId: PeerId, isComments: Bool, from segment: [ViewController]) -> Bool {
        guard GGChatTabs.isEnabled, !isComments, GGChatTabs.canMinimize(segment), let (key, _) = GGChatTabController.key(of: segment) else {
            return false
        }
        return key.peerId != peerId
    }

    private static func isOpenedInNewTab(_ location: NavigateToChatControllerParams.Location, from segment: [ViewController]) -> Bool {
        var isComments = false
        if case let .replyThread(message) = location, !message.isForumPost, !message.isMonoforumPost {
            isComments = true
        }
        return GGChatTabs.isOpenedInNewTab(peerId: location.peerId, isComments: isComments, from: segment)
    }

    private static func isCompact(_ root: NavigationController) -> Bool {
        if let layout = root.validLayout, case .compact = layout.metrics.widthClass {
            return true
        }
        return false
    }

    /// Telegram drops the current chat for the new one: it is pushed over it instead, and `push` makes a tab of the first.
    private static func openInNewTab(_ params: NavigateToChatControllerParams, root: TelegramRootController) -> Bool {
        // Not animated or with a stack of chats: the swipe to the next channel, which goes on in the same tab.
        guard case .default = params.keepStack, params.animated, !params.useBackAnimation, params.pushController == nil, params.chatNavigationStack.isEmpty, params.customChatNavigationStack == nil else {
            return false
        }
        guard GGChatTabs.isCompact(root), GGChatTabs.isOpenedInNewTab(params.chatLocation, from: GGChatTabs.segment(root: root)) else {
            return false
        }
        let newParams = params.ggKeepingStack()
        GGChatTabs.newTabParams = newParams
        navigateToChatControllerImpl(newParams)
        return true
    }

    /// Any screen pushed on the root stack. `true`: it is on the stack.
    private static func push(_ controller: ViewController, root: TelegramRootController, animated: Bool, completion: @escaping () -> Void) -> Bool {
        guard GGChatTabs.isEnabled, !GGChatTabs.isPushing, GGChatTabs.isCompact(root), case .default = controller.navigationPresentation else {
            return false
        }
        var target: (peerId: PeerId, isComments: Bool)?
        if let chat = controller as? ChatControllerImpl {
            guard case .standard(.default) = chat.mode, let peerId = chat.chatLocation.peerId else {
                return false
            }
            var isComments = false
            if case let .replyThread(message) = chat.chatLocation, !message.isForumPost, !message.isMonoforumPost {
                isComments = true
            }
            target = (peerId, isComments)
        } else if let chatList = controller as? ChatListController, case let .forum(peerId) = chatList.location {
            target = (peerId, false)
        } else if !(controller is PeerInfoScreen) {
            return false
        }

        let hasStory = root.viewControllers.contains(where: { $0 is StoryContainerScreen })
        let base = Array(root.viewControllers.prefix(while: { !($0 is StoryContainerScreen) }))
        var replaced: GGChatTabController?
        // Not animated: a tab or a session being restored, whose screens stay together.
        if animated, let target {
            let segment = GGChatTabs.segment(of: base)
            if GGChatTabs.isOpenedInNewTab(peerId: target.peerId, isComments: target.isComments, from: segment), let top = segment.last, let context = (controller as? ChatControllerImpl)?.context ?? (controller as? ChatListController)?.context, let (contentView, pictureHeight) = GGChatTabs.makePicture(of: top, context: context, size: root.view.bounds.size) {
                replaced = GGChatTabController(context: context, controllers: segment, contentView: contentView, pictureHeight: pictureHeight)
            }
        }
        if !hasStory && replaced == nil {
            return false
        }

        GGChatTabs.isPushing = true
        var cover: UIView?
        if hasStory {
            cover = GGChatTabs.leaveStory(root: root, pushing: controller)
            completion()
        } else {
            root.setViewControllers(base + [controller], animated: animated, completion: completion)
        }
        GGChatTabs.isPushing = false

        if let cover {
            // A chat that never loads isn't kept behind the picture.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                GGChatTabs.removeCover(cover)
            }
        }
        let previous = base.last
        GGChatTabs.whenShown(controller, over: previous, root: root, attempts: 60, completion: { isShown in
            if let cover {
                GGChatTabs.removeCover(cover)
            }
            if isShown, let replaced {
                GGChatTabs.minimizeCovered(replaced, under: controller, root: root)
            }
        })
        return true
    }

    /// Forwarding puts the chosen chat under the picker, over the chat the messages are from, and closes the picker when
    /// the new chat is ready. The first chat then goes to the panel.
    private static func willInsertForwardTarget(_ viewControllers: [UIViewController], root: TelegramRootController) {
        guard GGChatTabs.isEnabled, !GGChatTabs.isPushing, GGChatTabs.isCompact(root) else {
            return
        }
        guard let pickerIndex = viewControllers.firstIndex(where: { $0 is PeerSelectionController }), pickerIndex > 1, let chat = viewControllers[pickerIndex - 1] as? ChatControllerImpl, let peerId = chat.chatLocation.peerId, !root.viewControllers.contains(where: { $0 === chat }) else {
            return
        }
        let segment = GGChatTabs.segment(of: Array(viewControllers.prefix(pickerIndex - 1)))
        // The selection of messages was just ended: the picture is taken without it.
        guard GGChatTabs.isOpenedInNewTab(peerId: peerId, isComments: false, from: segment), let top = segment.last, let (contentView, pictureHeight) = GGChatTabs.makePicture(of: top, context: chat.context, size: root.view.bounds.size, afterScreenUpdates: true) else {
            return
        }
        guard let replaced = GGChatTabController(context: chat.context, controllers: segment, contentView: contentView, pictureHeight: pictureHeight) else {
            return
        }
        GGChatTabs.whenShown(chat, over: top, root: root, attempts: 100, completion: { isShown in
            if !isShown {
                return
            }
            // The picker is still sliding away.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                GGChatTabs.minimizeCovered(replaced, under: chat, root: root)
            }
        })
    }

    /// Calls back once the screen has taken the place of the previous one; `false`: it was closed, or never came.
    private static func whenShown(_ controller: ViewController, over previous: UIViewController?, root: TelegramRootController, attempts: Int, completion: @escaping (Bool) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak previous] in
            guard attempts > 0, root.viewControllers.contains(where: { $0 === controller }) else {
                completion(false)
                return
            }
            var isPreviousVisible = false
            if let previous, previous.isViewLoaded, previous.view.window != nil {
                isPreviousVisible = true
            }
            // The picker's owner sets the stack it remembers when it closes the picker: not to be changed before that.
            let hasPicker = root.viewControllers.contains(where: { $0 is PeerSelectionController })
            if controller.isViewLoaded && controller.view.window != nil && !isPreviousVisible && !hasPicker {
                completion(true)
            } else {
                GGChatTabs.whenShown(controller, over: previous, root: root, attempts: attempts - 1, completion: completion)
            }
        }
    }

    /// The new chat covers the old one's screens: they go to the panel, which comes up if it wasn't there.
    private static func minimizeCovered(_ tab: GGChatTabController, under controller: ViewController, root: TelegramRootController) {
        let controllers = root.viewControllers
        guard let first = tab.controllers.first, let index = controllers.firstIndex(where: { $0 === first }), controllers.count > index + tab.controllers.count, controllers[index + tab.controllers.count] === controller else {
            return
        }
        guard zip(controllers[index...], tab.controllers).allSatisfy({ $0 === $1 }), GGChatTabs.canMinimize(tab.controllers) else {
            return
        }
        let segment = tab.controllers
        root.ggHoldCurrentContentHeight()
        GGChatTabs.minimize(tab, root: root, topEdgeOffset: nil, velocity: nil, animated: false)
        // The new chat was opened anew (a forward's draft) while it had a tab: one of them is enough.
        var order: Int?
        for other in GGChatTabs.currentTabs(root: root) where other !== tab && other.holdsSameChat(as: controller) {
            order = GGTabOrder.number(of: other)
            root.minimizedContainer?.maximizeController(other, animated: false, completion: { _ in })
            other.isMinimized = false
        }
        root.setViewControllers(controllers.filter { controller in
            return !segment.contains(where: { $0 === controller })
        }, animated: false)
        GGChatTabs.didRestore(bottomController: controller, isOverOtherScreens: index > 1, order: order)
        root.ggReleaseContentHeight(transition: .animated(duration: 0.4, curve: .spring))
    }

    // MARK: Stories and notifications

    /// Closes the story and what was opened above it, under its picture. nil: there is no story.
    private static func leaveStory(root: TelegramRootController, pushing controller: ViewController?) -> UIView? {
        guard let index = root.viewControllers.firstIndex(where: { $0 is StoryContainerScreen }) else {
            return nil
        }
        let base = Array(root.viewControllers.prefix(index))
        let stories = root.viewControllers.compactMap { $0 as? StoryContainerScreen }
        let cover = root.view.snapshotView(afterScreenUpdates: false) ?? UIView()
        cover.frame = root.view.bounds
        root.view.addSubview(cover)
        root.view.endEditing(true)
        for story in stories {
            story.dismissWithoutTransitionOut()
        }
        root.setViewControllers(base + (controller.flatMap { [$0] } ?? []), animated: false)
        return cover
    }

    private static func removeCover(_ cover: UIView) {
        cover.isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.25, animations: {
            cover.alpha = 0.0
        }, completion: { _ in
            cover.removeFromSuperview()
        })
    }

    /// A notification pulled down, or tapped while its chat is open under other screens, showed a floating copy of the
    /// chat. `false`: it still does, over a gallery or a recording that a new chat would be behind of or break off.
    static func prepareToOpenFromNotification(window: Window1, root: TelegramRootController) -> Bool {
        guard GGChatTabs.isEnabled, GGChatTabs.isCompact(root) else {
            return false
        }
        var hasOverlay = false
        window.forEachViewController({ controller in
            if isOverlayControllerForChatNotificationOverlayPresentation(controller) {
                hasOverlay = true
                return false
            }
            return true
        }, excludeNavigationSubControllers: true)
        guard !hasOverlay, let top = root.topViewController as? ViewController, !isInlineControllerForChatNotificationOverlayPresentation(top) else {
            return false
        }
        if let chat = top as? ChatControllerImpl, chat.presentationInterfaceState.inputTextPanelState.mediaRecordingState != nil {
            return false
        }
        if let minimizedContainer = root.minimizedContainer, minimizedContainer.isExpanded {
            minimizedContainer.collapse()
        } else if let attachment = top as? AttachmentController {
            attachment.minimizeIfNeeded()
        } else if let browser = top as? BrowserScreen {
            browser.requestMinimize(topEdgeOffset: nil, initialVelocity: nil)
        }
        return true
    }

    // MARK: Opening in the background

    /// A tab without screens, as after a relaunch: the chat itself is opened with the tab, so nothing is read until then.
    private static func openInBackground(peerId: PeerId, context: AccountContext, root: TelegramRootController, menuView: UIView?) {
        // The preview goes with the menu.
        let picture = menuView.flatMap { GGChatTabs.previewPicture(in: $0, peerId: peerId, context: context, root: root) }
        let _ = (context.engine.data.get(
            TelegramEngine.EngineData.Item.Peer.RenderedPeer(id: peerId),
            TelegramEngine.EngineData.Item.Peer.CachedData(id: peerId)
        )
        |> deliverOnMainQueue).startStandalone(next: { [weak root] renderedPeer, cachedData in
            guard let root, let layout = root.validLayout, let peer = renderedPeer?.chatMainPeer else {
                return
            }
            // As navigation chooses between a forum's topics and its messages.
            var screen: GGSessionSnapshot.Screen = .chat(peerId: peerId.toInt64(), threadId: nil, messageId: nil, messageTimestamp: nil)
            if case let .channel(channel) = peer, channel.flags.contains(.isForum), !channel.flags.contains(.displayForumAsTabs) {
                var viewsAsMessages = false
                if let cachedData = cachedData as? CachedChannelData, case let .known(value) = cachedData.viewForumAsMessages {
                    viewsAsMessages = value
                }
                if !viewsAsMessages {
                    screen = .topics(peerId: peerId.toInt64())
                }
            }
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let title = peer.displayTitle(strings: presentationData.strings, displayOrder: presentationData.nameDisplayOrder)
            guard let tab = GGChatTabController(context: context, tab: GGSessionSnapshot.Tab(screens: [screen], title: title), size: layout.size, picture: picture) else {
                return
            }
            // A chat that has a tab keeps it, with its screens.
            if !GGChatTabs.currentTabs(root: root).contains(where: { $0.holdsSameChat(as: tab) }) {
                GGChatTabs.minimize(tab, root: root, topEdgeOffset: nil, velocity: nil, animated: false)
            }
            context.sharedContext.mainWindow?.present(UndoOverlayController(presentationData: presentationData, content: .info(title: nil, text: GGStrings.Interface.Tabs.openedInBackground, timeout: nil, customUndoText: nil), elevatedLayout: false, action: { _ in
                return false
            }), on: .root)
        })
    }

    /// The menu's preview of the chat, as wide as the screen and under the status bar.
    private static func previewPicture(in menuView: UIView, peerId: PeerId, context: AccountContext, root: TelegramRootController) -> (view: UIView, height: CGFloat)? {
        guard let layout = root.validLayout, !GGChatProtection.isProtected(account: context.account.id.gg, peerId: peerId) else {
            return nil
        }
        var views = [menuView]
        var preview: ViewController?
        while !views.isEmpty && preview == nil {
            let view = views.removeFirst()
            if let controller = view.next as? ViewController, controller is ChatControllerImpl || controller is ChatListController {
                preview = controller
            }
            views.append(contentsOf: view.subviews)
        }
        guard let preview, preview.view.bounds.width > 0.0, !GGChatTabController.showsProtectedContent([preview]), let snapshotView = preview.view.snapshotView(afterScreenUpdates: false) else {
            return nil
        }
        let contentView = UIView(frame: CGRect(origin: CGPoint(), size: layout.size))
        contentView.clipsToBounds = true
        contentView.backgroundColor = context.sharedContext.currentPresentationData.with { $0 }.theme.list.plainBackgroundColor
        let scale = layout.size.width / preview.view.bounds.width
        snapshotView.frame = CGRect(x: 0.0, y: layout.statusBarHeight ?? 0.0, width: layout.size.width, height: preview.view.bounds.height * scale)
        contentView.addSubview(snapshotView)
        return (contentView, layout.size.height)
    }

    // MARK: Forwarding and replying

    /// The chats in tabs, as the grid shows them: the picker lists them after the author, above the other chats.
    static func suggestedPeers(context: AccountContext) -> [EnginePeer] {
        return GGChatTabs.tabs.allObjects.filter { $0.isMinimized && $0.context === context }.sorted(by: {
            return (GGTabOrder.number(of: $0) ?? Int.max) < (GGTabOrder.number(of: $1) ?? Int.max)
        }).compactMap { $0.peer }
    }

    /// `displayChatListRows` marks Telegram's forward pickers, `forwardedMessageIds` Ghostgram's own.
    static func addForwardSuggestions(_ params: PeerSelectionControllerParams) {
        if params.filter.contains(.displayChatListRows) || !params.forwardedMessageIds.isEmpty {
            params.suggestedPeers += GGChatTabs.suggestedPeers(context: params.context)
        }
    }

    // MARK: Session

    /// Leaves the root screen only, whatever state the tabs and the screens above it are in.
    static func closeAll(root: TelegramRootController) {
        for tab in GGChatTabs.currentTabs(root: root) {
            tab.isMinimized = false
        }
        GGChatTabs.busyUntil = 0.0
        root.ggReleaseContentHeight(transition: .immediate)
        root.dismissMinimizedControllers(animated: false)
        if root.viewControllers.count > 1 {
            root.setViewControllers(Array(root.viewControllers.prefix(1)), animated: false)
        }
    }

    static func currentOrder(root: TelegramRootController) -> Int? {
        return GGChatTabs.segment(root: root).first.flatMap { GGTabOrder.number(of: $0) }
    }

    static func restoreCurrentOrder(_ order: Int, root: TelegramRootController) {
        if let bottomController = GGChatTabs.segment(root: root).first {
            GGTabOrder.set(order, for: bottomController)
        }
    }

    static func savedTabs(root: TelegramRootController) -> [GGSessionSnapshot.Tab]? {
        let tabs = GGChatTabs.currentTabs(root: root).compactMap { tab -> GGSessionSnapshot.Tab? in
            guard let screens = tab.describedScreens() else {
                return nil
            }
            return GGSessionSnapshot.Tab(screens: screens, title: tab.titleText, order: GGTabOrder.number(of: tab))
        }
        return tabs.isEmpty ? nil : tabs
    }

    static func restore(_ tabs: [GGSessionSnapshot.Tab], context: AccountContext, root: TelegramRootController) {
        guard GGSessionSettings.chatTabs.value, let layout = root.validLayout, case .compact = layout.metrics.widthClass else {
            return
        }
        for tab in tabs {
            if let controller = GGChatTabController(context: context, tab: tab, size: layout.size) {
                if let order = tab.order {
                    GGTabOrder.set(order, for: controller)
                }
                GGChatTabs.minimize(controller, root: root, topEdgeOffset: nil, velocity: nil, animated: false)
            }
        }
    }
}

private extension NavigateToChatControllerParams {
    func ggKeepingStack() -> NavigateToChatControllerParams {
        return NavigateToChatControllerParams(
            navigationController: self.navigationController,
            chatController: self.chatController,
            context: self.context,
            chatLocation: self.chatLocation,
            chatLocationContextHolder: self.chatLocationContextHolder,
            subject: self.subject,
            botStart: self.botStart,
            attachBotStart: self.attachBotStart,
            botAppStart: self.botAppStart,
            updateTextInputState: self.updateTextInputState,
            activateInput: self.activateInput,
            keepStack: .always,
            useExisting: self.useExisting,
            useBackAnimation: self.useBackAnimation,
            purposefulAction: self.purposefulAction,
            scrollToEndIfExists: self.scrollToEndIfExists,
            activateMessageSearch: self.activateMessageSearch,
            peekData: self.peekData,
            reportReason: self.reportReason,
            animated: self.animated,
            forceAnimatedScroll: self.forceAnimatedScroll,
            options: self.options,
            parentGroupId: self.parentGroupId,
            chatListFilter: self.chatListFilter,
            chatNavigationStack: self.chatNavigationStack,
            changeColors: self.changeColors,
            setupController: self.setupController,
            pushController: self.pushController,
            completion: self.completion,
            chatListCompletion: self.chatListCompletion,
            forceOpenChat: self.forceOpenChat,
            customChatNavigationStack: self.customChatNavigationStack,
            skipAgeVerification: self.skipAgeVerification,
            showsUnreadChatsBackBadge: self.showsUnreadChatsBackBadge,
            feedRecommendationVisit: self.feedRecommendationVisit,
            opensFromNewsForYou: self.opensFromNewsForYou,
            translationVisit: self.translationVisit
        )
    }
}

// MARK: - The gesture

private var ggChatTabGestureKey: UInt8 = 0

/// Pulls the chat down by its title: the screen follows the finger as a card with the chat list behind it, and either
/// goes to the panel or comes back.
private final class GGChatTabGesture: NSObject, UIGestureRecognizerDelegate {
    private final class Drag {
        let card: UIView
        let contentView: UIView
        let pictureHeight: CGFloat
        let dimView: UIView
        let segment: [ViewController]
        /// How many screens stayed on the stack.
        let controllerCountBelow: Int
        let heldChats: [ChatControllerImpl]
        let startTranslation: CGFloat
        var isPastThreshold = false

        init(card: UIView, contentView: UIView, pictureHeight: CGFloat, dimView: UIView, segment: [ViewController], controllerCountBelow: Int, heldChats: [ChatControllerImpl], startTranslation: CGFloat) {
            self.card = card
            self.contentView = contentView
            self.pictureHeight = pictureHeight
            self.dimView = dimView
            self.segment = segment
            self.controllerCountBelow = controllerCountBelow
            self.heldChats = heldChats
            self.startTranslation = startTranslation
        }
    }

    private static let threshold: CGFloat = 100.0
    private static let dimAlpha: CGFloat = 0.25

    private weak var root: TelegramRootController?
    private let context: AccountContext
    private var drag: Drag?
    private let feedback = UIImpactFeedbackGenerator(style: .light)

    static func install(root: TelegramRootController, context: AccountContext) {
        if objc_getAssociatedObject(root, &ggChatTabGestureKey) != nil {
            return
        }
        let gesture = GGChatTabGesture(root: root, context: context)
        objc_setAssociatedObject(root, &ggChatTabGestureKey, gesture, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        let recognizer = UIPanGestureRecognizer(target: gesture, action: #selector(GGChatTabGesture.pan(_:)))
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = gesture
        root.view.addGestureRecognizer(recognizer)
    }

    private init(root: TelegramRootController, context: AccountContext) {
        self.root = root
        self.context = context

        super.init()
    }

    // MARK: When

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard GGSessionSettings.chatTabs.value, self.drag == nil, let root = self.root, root.ggHeldContentHeight == nil, let layout = root.validLayout, case .compact = layout.metrics.widthClass else {
            return false
        }
        guard let top = root.viewControllers.last as? ViewController, top.isViewLoaded, let touchedView = touch.view, touchedView.isDescendant(of: top.view) else {
            return false
        }
        if let chat = top as? ChatControllerImpl {
            guard case .standard(.default) = chat.mode, chat.presentationInterfaceState.inputTextPanelState.mediaRecordingState == nil else {
                return false
            }
        } else if let chatList = top as? ChatListController, case .forum = chatList.location {
        } else {
            return false
        }
        // Not while the screen is being pushed or popped.
        let frame = top.view.convert(top.view.bounds, to: root.view)
        if abs(frame.minX) > 0.5 || abs(frame.minY) > 0.5 {
            return false
        }
        let height = max((layout.statusBarHeight ?? 0.0) + 44.0, min(top.cleanNavigationHeight, (layout.statusBarHeight ?? 0.0) + 80.0))
        if touch.location(in: root.view).y > height {
            return false
        }
        let segment = GGChatTabs.segment(root: root)
        return GGChatTabs.canMinimize(segment)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let recognizer = gestureRecognizer as? UIPanGestureRecognizer, let view = recognizer.view else {
            return false
        }
        let velocity = recognizer.velocity(in: view)
        return velocity.y > 0.0 && velocity.y > abs(velocity.x) * 1.3
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return otherGestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer.view is UIScrollView
    }

    // MARK: Following the finger

    @objc private func pan(_ recognizer: UIPanGestureRecognizer) {
        guard let view = recognizer.view else {
            return
        }
        let translation = recognizer.translation(in: view).y
        switch recognizer.state {
        case .began:
            self.begin(startTranslation: translation)
            if self.drag == nil {
                recognizer.isEnabled = false
                recognizer.isEnabled = true
            }
        case .changed:
            guard let drag = self.drag else {
                return
            }
            let offset = max(0.0, translation - drag.startTranslation)
            drag.card.frame.origin.y = offset
            drag.dimView.alpha = GGChatTabGesture.dimAlpha * (1.0 - min(1.0, offset / max(1.0, view.bounds.height)))
            let isPastThreshold = offset > GGChatTabGesture.threshold
            if isPastThreshold != drag.isPastThreshold {
                drag.isPastThreshold = isPastThreshold
                if isPastThreshold {
                    self.feedback.impactOccurred()
                }
            }
        case .ended:
            guard let drag = self.drag else {
                return
            }
            let velocity = recognizer.velocity(in: view).y
            let offset = drag.card.frame.minY
            if (offset > GGChatTabGesture.threshold && velocity > -200.0) || (offset > 20.0 && velocity > 600.0) {
                self.commit(drag, velocity: velocity)
            } else {
                self.cancel(drag)
            }
        case .cancelled, .failed:
            if let drag = self.drag {
                self.cancel(drag)
            }
        default:
            break
        }
    }

    private func begin(startTranslation: CGFloat) {
        guard let root = self.root else {
            return
        }
        let segment = GGChatTabs.segment(root: root)
        let bounds = root.view.bounds
        guard let top = segment.last, let (contentView, pictureHeight) = GGChatTabs.makePicture(of: top, context: self.context, size: bounds.size) else {
            return
        }
        self.feedback.prepare()

        let card = UIView(frame: bounds)
        card.clipsToBounds = true
        card.layer.allowsGroupOpacity = true
        card.layer.cornerRadius = 25.0
        applySmoothRoundedCorners(card.layer)
        card.addSubview(contentView)

        let dimView = UIView(frame: bounds)
        dimView.backgroundColor = .black
        dimView.alpha = GGChatTabGesture.dimAlpha

        let heldChats = segment.compactMap { $0 as? ChatControllerImpl }.filter { GGReopenReadHold.isHeld($0) }
        self.drag = Drag(card: card, contentView: contentView, pictureHeight: pictureHeight, dimView: dimView, segment: segment, controllerCountBelow: root.viewControllers.count - segment.count, heldChats: heldChats, startTranslation: startTranslation)

        root.view.addSubview(dimView)
        root.view.addSubview(card)
        root.setViewControllers(root.viewControllers.filter { controller in
            return !segment.contains(where: { $0 === controller })
        }, animated: false)
    }

    private func commit(_ drag: Drag, velocity: CGFloat) {
        guard let root = self.root, let layout = root.validLayout, let tab = GGChatTabController(context: self.context, controllers: drag.segment, contentView: drag.contentView, pictureHeight: drag.pictureHeight) else {
            self.cancel(drag)
            return
        }
        self.drag = nil
        let offset = drag.card.frame.minY
        let distance = max(1.0, layout.size.height - offset)
        GGChatTabs.minimize(tab, root: root, topEdgeOffset: offset - layout.insets(options: [.statusBar]).top, velocity: min(8.0, max(0.0, velocity) / distance), animated: true)
        drag.card.removeFromSuperview()
        UIView.animate(withDuration: 0.25, animations: {
            drag.dimView.alpha = 0.0
        }, completion: { _ in
            drag.dimView.removeFromSuperview()
        })
    }

    private func cancel(_ drag: Drag) {
        UIView.animate(withDuration: 0.35, delay: 0.0, usingSpringWithDamping: 1.0, initialSpringVelocity: 0.0, options: [], animations: {
            drag.card.frame.origin.y = 0.0
            drag.dimView.alpha = GGChatTabGesture.dimAlpha
        }, completion: { _ in
            self.drag = nil
            drag.dimView.removeFromSuperview()
            if let root = self.root {
                // Below a screen that was opened meanwhile (a notification).
                var controllers = root.viewControllers.filter { controller in
                    return !drag.segment.contains(where: { $0 === controller })
                }
                controllers.insert(contentsOf: drag.segment as [UIViewController], at: min(drag.controllerCountBelow, controllers.count))
                root.setViewControllers(controllers, animated: false)
                // Leaving the chat for the drag ended its held reads.
                for chat in drag.heldChats {
                    GGReopenReadHold.hold(chat)
                }
            }
            UIView.animate(withDuration: 0.12, delay: 0.08, options: [], animations: {
                drag.card.alpha = 0.0
            }, completion: { _ in
                drag.card.removeFromSuperview()
            })
        })
    }
}

private var ggTabListGestureKey: UInt8 = 0

/// A swipe up on the bottom bar opens the list of tabs, as on the address bar of a browser: a chat's text field or
/// a channel's button, or the tab bar.
private final class GGTabListGesture: NSObject, UIGestureRecognizerDelegate {
    private weak var root: TelegramRootController?
    private let context: AccountContext
    private weak var touchedView: UIView?
    /// Moves the chat's card under the finger.
    private weak var container: GGTabGridContainer?
    private var start = CGPoint()
    private var startTranslation = CGPoint()
    private var isPastThreshold = false
    private let feedback = UIImpactFeedbackGenerator(style: .light)

    static func install(root: TelegramRootController, context: AccountContext) {
        if objc_getAssociatedObject(root, &ggTabListGestureKey) != nil {
            return
        }
        let gesture = GGTabListGesture(root: root, context: context)
        objc_setAssociatedObject(root, &ggTabListGestureKey, gesture, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        let recognizer = UIPanGestureRecognizer(target: gesture, action: #selector(GGTabListGesture.pan(_:)))
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = gesture
        root.view.addGestureRecognizer(recognizer)
    }

    private init(root: TelegramRootController, context: AccountContext) {
        self.root = root
        self.context = context

        super.init()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        self.touchedView = nil
        guard GGChatTabs.isEnabled, !GGChatTabs.isBusy, let root = self.root, root.ggHeldContentHeight == nil, let layout = root.validLayout, case .compact = layout.metrics.widthClass else {
            return false
        }
        // With the keyboard up, a swipe on the text field is for its text.
        guard (layout.inputHeight ?? 0.0).isZero, let top = root.viewControllers.last as? ViewController, top.isViewLoaded, let touchedView = touch.view, touchedView.isDescendant(of: top.view) else {
            return false
        }
        // Not while the screen is being pushed or popped.
        let frame = top.view.convert(top.view.bounds, to: root.view)
        if abs(frame.minX) > 0.5 || abs(frame.minY) > 0.5 {
            return false
        }
        if let chat = top as? ChatControllerImpl {
            guard self.isOnBottomPanel(touch, touchedView: touchedView, chat: chat), GGChatTabs.canMinimize(GGChatTabs.segment(root: root)) else {
                return false
            }
        } else if let tabBarController = top as? TabBarControllerImpl {
            guard let minimizedContainer = root.minimizedContainer, !minimizedContainer.controllers.isEmpty else {
                return false
            }
            // The strip at the edge is for a hidden tab bar.
            let location = touch.location(in: tabBarController.view)
            if tabBarController.isPointInsideContentArea(point: location) && location.y < tabBarController.view.bounds.height - layout.intrinsicInsets.bottom - 24.0 {
                return false
            }
        } else {
            return false
        }
        self.touchedView = touchedView
        return true
    }

    private func isOnBottomPanel(_ touch: UITouch, touchedView: UIView, chat: ChatControllerImpl) -> Bool {
        let state = chat.presentationInterfaceState
        guard case .standard(.default) = chat.mode, state.inputTextPanelState.mediaRecordingState == nil, state.interfaceState.selectionState == nil else {
            return false
        }
        // The sticker panel is expanded by the same swipe.
        if case .media = state.inputMode {
            return false
        }
        guard let panelNode = chat.chatDisplayNode.inputPanelNode, touch.location(in: panelNode.view).y >= 0.0 else {
            return false
        }
        // Held and moved up, these lock a recording and offer ways to send.
        if let textPanelNode = panelNode as? ChatTextInputPanelNode {
            if touchedView.isDescendant(of: textPanelNode.mediaActionButtons.view) || touchedView.isDescendant(of: textPanelNode.sendActionButtons.view) {
                return false
            }
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let recognizer = gestureRecognizer as? UIPanGestureRecognizer, let view = recognizer.view else {
            return false
        }
        let velocity = recognizer.velocity(in: view)
        return velocity.y < 0.0 && -velocity.y > abs(velocity.x) * 1.3
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return otherGestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer.view is UIScrollView
    }

    /// The tab bar's recognizer takes every touch from the start; it is cancelled once the list opens.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return !(otherGestureRecognizer is UIPanGestureRecognizer)
    }

    @objc private func pan(_ recognizer: UIPanGestureRecognizer) {
        guard let view = recognizer.view else {
            return
        }
        let translation = recognizer.translation(in: view)
        switch recognizer.state {
        case .began:
            self.begin(recognizer, view: view, translation: translation)
        case .changed:
            guard let container = self.container else {
                return
            }
            let offset = self.offset(translation)
            container.ggMoveInteractiveCard(start: self.start, translation: offset)
            let isPastThreshold = offset.y < -GGTabListGesture.threshold
            if isPastThreshold != self.isPastThreshold {
                self.isPastThreshold = isPastThreshold
                if isPastThreshold {
                    self.feedback.impactOccurred()
                }
            }
        case .ended:
            guard let container = self.container else {
                return
            }
            self.container = nil
            let velocity = recognizer.velocity(in: view).y
            container.ggFinishInteractiveCard(commit: velocity < -300.0 || (self.offset(translation).y < -GGTabListGesture.threshold && velocity < 300.0))
        case .cancelled, .failed:
            self.container?.ggFinishInteractiveCard(commit: false)
            self.container = nil
        default:
            break
        }
    }

    private static let threshold: CGFloat = 60.0

    private func offset(_ translation: CGPoint) -> CGPoint {
        return CGPoint(x: translation.x - self.startTranslation.x, y: translation.y - self.startTranslation.y)
    }

    private func begin(_ recognizer: UIPanGestureRecognizer, view: UIView, translation: CGPoint) {
        self.container = nil
        guard let root = self.root else {
            return
        }
        // The touch is over for everything under the finger: a tab isn't chosen, a button isn't pressed, a menu doesn't open.
        var current = self.touchedView
        self.touchedView = nil
        while let view = current {
            for other in view.gestureRecognizers ?? [] where other !== recognizer && other.isEnabled {
                other.isEnabled = false
                other.isEnabled = true
            }
            current = view === root.view ? nil : view.superview
        }
        self.feedback.prepare()
        if root.viewControllers.last is ChatControllerImpl {
            self.start = recognizer.location(in: view)
            self.startTranslation = translation
            self.isPastThreshold = false
            self.container = GGChatTabs.beginOpeningList(root: root, context: self.context)
            self.container?.ggMoveInteractiveCard(start: self.start, translation: CGPoint())
        } else {
            self.feedback.impactOccurred()
            GGChatTabs.openList(root: root)
        }
    }
}
