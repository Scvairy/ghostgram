// Compiled into MinimizedContainer (filegroup //Ghostgram/GGHooks:MinimizedContainerHookSources). The minimized chats,
// mini apps and web pages as a grid of previews, as a browser shows its tabs (chat tabs, GGChatTabs in TelegramUI). It
// takes the place of MinimizedContainerImpl, Telegram's panel with a stack of cards, while chat tabs are on
// (GGNavigationHooks.hidesMinimizedPanel): closed, it shows nothing and takes no room.
//
// - A card minimized with the grid closed slides off the bottom of the screen. With a list request
//   (GGNavigationHooks.openingMinimizedList) it shrinks into its place in the grid, or first follows the finger.
// - A chosen card grows from its place to the full screen; NavigationController then puts the screen itself there.
// - Only the button at the bottom or a card closes the grid, not scrolling past its end.

import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import ComponentFlow
import TelegramPresentationData
import AccountContext
import AlertComponent
import GlassControls
import GGCore

/// The container for a card while chat tabs are on; nil: Telegram's own one is used.
public func ggTabGridContainer(_ current: MinimizedContainer?, sharedContext: SharedAccountContext) -> MinimizedContainer? {
    if !GGNavigationHooks.isMinimizedPanelHidden {
        return nil
    }
    return (current as? GGTabGridContainer) ?? GGTabGridContainer(sharedContext: sharedContext)
}

/// What a container is made anew from when chat tabs are switched on or off.
public struct GGMinimizedEntry {
    public let controller: MinimizableController
    public let beforeMaximize: (NavigationController, @escaping () -> Void) -> Void
}

/// The places of tabs in the grid, in the order they first became tabs. An opened tab keeps its place: the number stays
/// with the screen itself, or with the bottom one of a chat tab's screens (GGChatTabs).
public enum GGTabOrder {
    private static let numbers = NSMapTable<AnyObject, NSNumber>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    private static var last = 0

    public static func number(of object: AnyObject) -> Int? {
        return GGTabOrder.numbers.object(forKey: object)?.intValue
    }

    public static func set(_ number: Int, for object: AnyObject) {
        GGTabOrder.last = max(GGTabOrder.last, number)
        GGTabOrder.numbers.setObject(NSNumber(value: number), forKey: object)
    }

    static func numberOrNew(for object: AnyObject) -> Int {
        if let number = GGTabOrder.number(of: object) {
            return number
        }
        let number = GGTabOrder.last + 1
        GGTabOrder.set(number, for: object)
        return number
    }
}

private let cardCornerRadius: CGFloat = 16.0
private let cardTitleHeight: CGFloat = 32.0

/// The picture of a minimized screen, left over the screen until that has drawn itself. A touch takes it away.
private final class ReturnedPictureView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        self.removeFromSuperview()
        return nil
    }
}

private struct CardPose {
    var frame: CGRect
    /// The part of the screen above the frame, in the screen's own points.
    var crop: CGFloat
    var cornerRadius: CGFloat
    /// The title, the close button and the outline.
    var chromeAlpha: CGFloat
}

private final class CardView: UIView, UIGestureRecognizerDelegate {
    private let clipView = UIView()
    private let hostView = UIView()
    private let closeButton = UIButton(type: .custom)
    private let closeBackgroundView = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    private let closeIconView = UIImageView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()

    private(set) var picture: UIView?
    private var naturalSize: CGSize
    private var pose: CardPose?

    var tapped: (() -> Void)?
    var closeTapped: (() -> Void)?
    /// The card is held to be moved to another place.
    var held: ((UILongPressGestureRecognizer) -> Void)?

    init(naturalSize: CGSize) {
        self.naturalSize = naturalSize

        super.init(frame: CGRect())

        self.clipView.clipsToBounds = true
        self.clipView.layer.cornerCurve = .continuous
        self.clipView.isUserInteractionEnabled = false
        self.hostView.layer.anchorPoint = CGPoint()
        self.clipView.addSubview(self.hostView)
        self.addSubview(self.clipView)

        self.titleLabel.font = Font.medium(13.0)
        self.titleLabel.lineBreakMode = .byTruncatingTail
        self.addSubview(self.titleLabel)
        self.iconView.contentMode = .scaleAspectFill
        self.iconView.clipsToBounds = true
        self.iconView.layer.cornerRadius = 9.0
        self.addSubview(self.iconView)

        self.closeBackgroundView.isUserInteractionEnabled = false
        self.closeBackgroundView.clipsToBounds = true
        self.closeBackgroundView.layer.cornerRadius = 13.0
        self.closeButton.addSubview(self.closeBackgroundView)
        self.closeIconView.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11.0, weight: .bold))
        self.closeIconView.contentMode = .center
        self.closeButton.addSubview(self.closeIconView)
        self.closeButton.addTarget(self, action: #selector(self.closePressed), for: .touchUpInside)
        self.addSubview(self.closeButton)

        self.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.tapGesture(_:))))
        let panRecognizer = UIPanGestureRecognizer(target: self, action: #selector(self.panGesture(_:)))
        panRecognizer.delegate = self
        self.addGestureRecognizer(panRecognizer)
        let holdRecognizer = UILongPressGestureRecognizer(target: self, action: #selector(self.holdGesture(_:)))
        holdRecognizer.minimumPressDuration = 0.35
        self.addGestureRecognizer(holdRecognizer)
        self.layer.shadowColor = UIColor.black.cgColor
        self.layer.shadowRadius = 18.0
        self.layer.shadowOffset = CGSize(width: 0.0, height: 8.0)
        self.layer.shadowOpacity = 0.0

        self.isAccessibilityElement = true
        self.accessibilityTraits = .button
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(theme: PresentationTheme, strings: PresentationStrings) {
        self.titleLabel.textColor = theme.list.itemPrimaryTextColor
        self.iconView.tintColor = theme.list.itemPrimaryTextColor
        self.closeIconView.tintColor = theme.list.itemPrimaryTextColor
        self.closeBackgroundView.effect = UIBlurEffect(style: theme.overallDarkAppearance ? .systemThinMaterialDark : .systemThinMaterialLight)
        self.clipView.backgroundColor = theme.list.plainBackgroundColor
        self.clipView.layer.borderColor = theme.list.itemPrimaryTextColor.withAlphaComponent(0.12).cgColor
        self.accessibilityCustomActions = [UIAccessibilityCustomAction(name: strings.Common_Close, actionHandler: { [weak self] _ in
            self?.closeTapped?()
            return true
        })]
    }

    func update(title: String?) {
        self.titleLabel.text = title
        self.accessibilityLabel = title
        self.layoutTitle()
    }

    func update(icon: UIImage?) {
        self.iconView.image = icon
        self.layoutTitle()
    }

    /// The screen's own view, or the picture that replaces it.
    func setPicture(_ view: UIView) {
        if let picture = self.picture, picture !== view {
            picture.removeFromSuperview()
        }
        self.picture = view
        if view.bounds.width > 0.0 && view.bounds.height > 0.0 {
            self.naturalSize = view.bounds.size
        }
        view.frame = CGRect(origin: CGPoint(), size: self.naturalSize)
        self.hostView.addSubview(view)
        if let pose = self.pose {
            self.apply(pose)
        }
    }

    func apply(_ pose: CardPose) {
        self.pose = pose
        self.frame = pose.frame
        let scale = pose.frame.width / max(1.0, self.naturalSize.width)
        self.clipView.frame = CGRect(origin: CGPoint(), size: pose.frame.size)
        self.clipView.layer.cornerRadius = pose.cornerRadius
        self.clipView.layer.borderWidth = pose.chromeAlpha > 0.0 ? UIScreenPixel : 0.0
        self.hostView.bounds = CGRect(origin: CGPoint(), size: self.naturalSize)
        self.hostView.transform = CGAffineTransform(scaleX: scale, y: scale)
        self.hostView.center = CGPoint(x: 0.0, y: -pose.crop * scale)
        self.closeButton.frame = CGRect(x: pose.frame.width - 44.0, y: 0.0, width: 44.0, height: 44.0)
        self.closeBackgroundView.frame = CGRect(x: 10.0, y: 8.0, width: 26.0, height: 26.0)
        self.closeIconView.frame = self.closeBackgroundView.frame
        for view in [self.closeButton, self.titleLabel, self.iconView] {
            view.alpha = pose.chromeAlpha
        }
        self.layoutTitle()
    }

    private func layoutTitle() {
        guard let pose = self.pose else {
            return
        }
        let iconWidth: CGFloat = self.iconView.image == nil ? 0.0 : 18.0 + 6.0
        let titleWidth = max(0.0, min(ceil(self.titleLabel.sizeThatFits(CGSize(width: 1000.0, height: 20.0)).width), pose.frame.width - iconWidth - 8.0))
        let x = floor((pose.frame.width - iconWidth - titleWidth) * 0.5)
        self.iconView.frame = CGRect(x: x, y: pose.frame.height + 8.0, width: 18.0, height: 18.0)
        self.titleLabel.frame = CGRect(x: x + iconWidth, y: pose.frame.height + 7.0, width: titleWidth, height: 20.0)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        return self.bounds.inset(by: UIEdgeInsets(top: 0.0, left: 0.0, bottom: -cardTitleHeight, right: 0.0)).contains(point)
    }

    override func accessibilityActivate() -> Bool {
        self.tapped?()
        return true
    }

    @objc private func closePressed() {
        self.closeTapped?()
    }

    @objc private func tapGesture(_ recognizer: UITapGestureRecognizer) {
        if case .ended = recognizer.state {
            self.tapped?()
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let recognizer = gestureRecognizer as? UIPanGestureRecognizer else {
            return true
        }
        let velocity = recognizer.velocity(in: self)
        return velocity.x < 0.0 && -velocity.x > abs(velocity.y) * 1.3
    }

    @objc private func holdGesture(_ recognizer: UILongPressGestureRecognizer) {
        self.held?(recognizer)
    }

    /// Raised above the grid while it is held.
    func setLifted(_ value: Bool) {
        self.layer.shadowPath = UIBezierPath(roundedRect: self.clipView.frame, cornerRadius: self.clipView.layer.cornerRadius).cgPath
        self.layer.shadowOpacity = value ? 0.3 : 0.0
        self.transform = value ? CGAffineTransform(scaleX: 1.05, y: 1.05) : .identity
    }

    @objc private func panGesture(_ recognizer: UIPanGestureRecognizer) {
        let offset = min(0.0, recognizer.translation(in: self.superview).x)
        switch recognizer.state {
        case .changed:
            self.transform = CGAffineTransform(translationX: offset, y: 0.0)
            self.alpha = max(0.3, 1.0 + offset / max(1.0, self.bounds.width * 1.5))
        case .ended, .cancelled, .failed:
            UIView.animate(withDuration: 0.3, delay: 0.0, options: [.allowUserInteraction], animations: {
                self.transform = .identity
                self.alpha = 1.0
            })
            if case .ended = recognizer.state, offset < -self.bounds.width * 0.45 || recognizer.velocity(in: self).x < -600.0 {
                self.closeTapped?()
            }
        default:
            break
        }
    }
}

/// A display link keeps its target.
private final class GGDisplayLinkTarget: NSObject {
    private let f: () -> Void

    init(_ f: @escaping () -> Void) {
        self.f = f
    }

    @objc func tick() {
        self.f()
    }
}

public final class GGTabGridContainer: ASDisplayNode, MinimizedContainer {
    private final class Item {
        let controller: MinimizableController
        let topEdgeOffset: CGFloat?
        let beforeMaximize: (NavigationController, @escaping () -> Void) -> Void
        let card: CardView
        /// Its place in the grid (GGTabOrder).
        var order: Int
        let titleDisposable = MetaDisposable()
        var isRemoved = false

        init(controller: MinimizableController, topEdgeOffset: CGFloat?, beforeMaximize: @escaping (NavigationController, @escaping () -> Void) -> Void, card: CardView) {
            self.controller = controller
            self.topEdgeOffset = topEdgeOffset
            self.beforeMaximize = beforeMaximize
            self.card = card
            self.order = GGTabOrder.numberOrNew(for: controller)
        }

        deinit {
            self.titleDisposable.dispose()
        }

        /// A chat tab: its picture is of the whole screen, and it is put on the stack by NavigationController.
        var isStack: Bool {
            return self.controller is GGMinimizedStack
        }
    }

    private let sharedContext: SharedAccountContext
    private var presentationData: PresentationData
    private var presentationDataDisposable: Disposable?

    public weak var navigationController: NavigationController?
    public private(set) var isExpanded = false
    public var willMaximize: ((MinimizedContainer) -> Void)?
    public var willDismiss: ((MinimizedContainer) -> Void)?
    public var didDismiss: ((MinimizedContainer) -> Void)?
    public private(set) var statusBarStyle: StatusBarStyle = .Ignore
    public var statusBarStyleUpdated: (() -> Void)?

    private let backgroundView = UIView()
    private let scrollView = UIScrollView()
    private let controls = ComponentView<Empty>()
    private let controlsView = UIView()
    /// The cards on their way between the screen and the grid, above everything else.
    private let flightView = UIView()

    /// The last minimized one is at the end; the grid shows them by `order`.
    private var items: [Item] = []
    /// The card that follows the finger.
    private weak var interactiveItem: Item?
    /// The card of the screen the grid was opened from: closing the grid brings it back.
    private weak var returnItem: Item?
    /// The card held to be moved to another place, where the finger is on the screen, and the card's centre from it.
    private var heldItem: Item?
    private var heldPoint = CGPoint()
    private var heldOffset = CGPoint()
    private var heldScrollLink: CADisplayLink?
    /// A card is moving, and the grid opens or closes with it.
    private var isInFlight = false
    private var validLayout: ContainerViewLayout?

    public var controllers: [MinimizableController] {
        return self.items.map { $0.controller }
    }

    public var ggEntries: [GGMinimizedEntry] {
        return self.items.map { GGMinimizedEntry(controller: $0.controller, beforeMaximize: $0.beforeMaximize) }
    }

    public init(sharedContext: SharedAccountContext) {
        self.sharedContext = sharedContext
        self.presentationData = sharedContext.currentPresentationData.with { $0 }

        super.init()

        self.scrollView.contentInsetAdjustmentBehavior = .never
        self.scrollView.alwaysBounceVertical = true
        self.scrollView.showsVerticalScrollIndicator = false
        self.scrollView.clipsToBounds = false
        self.scrollView.scrollsToTop = false
        self.flightView.isUserInteractionEnabled = false
        for view in [self.backgroundView, self.scrollView, self.controlsView, self.flightView] {
            self.view.addSubview(view)
        }
        self.view.accessibilityViewIsModal = false
        // Closed until it is asked for: a tab may be added without opening it (a session being restored).
        self.backgroundView.alpha = 0.0
        self.setGridVisibility(0.0, transition: .immediate)
        self.updateTheme()

        self.presentationDataDisposable = (sharedContext.presentationData
        |> deliverOnMainQueue).startStrict(next: { [weak self] presentationData in
            guard let self, self.presentationData.theme !== presentationData.theme || self.presentationData.strings !== presentationData.strings else {
                return
            }
            self.presentationData = presentationData
            self.updateTheme()
            self.updateControls(transition: .immediate)
        })
    }

    deinit {
        self.presentationDataDisposable?.dispose()
        self.heldScrollLink?.invalidate()
    }

    private func updateTheme() {
        self.backgroundView.backgroundColor = self.presentationData.theme.list.blocksBackgroundColor
        for item in self.items {
            item.card.update(theme: self.presentationData.theme, strings: self.presentationData.strings)
        }
        if self.isExpanded {
            self.updateStatusBarStyle()
        }
    }

    override public func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if self.isInFlight {
            return self.view
        }
        if !self.isExpanded {
            return nil
        }
        if let controlsView = self.controls.view, let result = controlsView.hitTest(self.view.convert(point, to: controlsView), with: event) {
            return result
        }
        return self.scrollView.hitTest(self.view.convert(point, to: self.scrollView), with: event) ?? self.view
    }

    // MARK: Geometry

    private var currentLayout: ContainerViewLayout? {
        return self.validLayout ?? self.navigationController?.validLayout
    }

    /// Where the top of a sheet is while it is open.
    private func sheetTop(_ layout: ContainerViewLayout) -> CGFloat {
        let top = layout.insets(options: [.statusBar]).top
        return layout.size.width < layout.size.height ? top + 10.0 : top
    }

    private func isFullscreen(_ item: Item) -> Bool {
        return item.isStack || item.controller.isFullscreen
    }

    /// The part of the screen's own view above the visible sheet.
    private func sheetCrop(_ item: Item, layout: ContainerViewLayout) -> CGFloat {
        if self.isFullscreen(item) || item.controller.minimizedTopEdgeOffset == nil {
            return 0.0
        }
        return self.sheetTop(layout)
    }

    private func fullPose(_ item: Item, layout: ContainerViewLayout) -> CardPose {
        let top = self.isFullscreen(item) ? 0.0 : self.sheetTop(layout)
        return CardPose(
            frame: CGRect(x: 0.0, y: top, width: layout.size.width, height: layout.size.height - top),
            crop: self.sheetCrop(item, layout: layout),
            cornerRadius: self.isFullscreen(item) ? layout.screenCornerRadii.topLeft : 25.0,
            chromeAlpha: 0.0
        )
    }

    /// Where the screen was as it was let go.
    private func startPose(_ item: Item, layout: ContainerViewLayout) -> CardPose {
        var pose = self.fullPose(item, layout: layout)
        if let topEdgeOffset = item.topEdgeOffset {
            pose.frame.origin.y = layout.insets(options: [.statusBar]).top + topEdgeOffset
        } else if !self.isFullscreen(item) {
            pose.frame.origin.y += (item.controller.minimizedTopEdgeOffset ?? 0.0) - (item.controller.minimizedBounds?.minY ?? 0.0)
        }
        return pose
    }

    private func hiddenPose(_ item: Item, layout: ContainerViewLayout) -> CardPose {
        var pose = self.fullPose(item, layout: layout)
        pose.frame.origin.y = layout.size.height + 20.0
        return pose
    }

    private func gridMetrics(_ layout: ContainerViewLayout) -> (columns: Int, cardSize: CGSize, left: CGFloat, top: CGFloat, spacing: CGFloat, contentHeight: CGFloat) {
        let spacing: CGFloat = 16.0
        let left = max(layout.safeInsets.left, layout.additionalInsets.left) + spacing
        let right = max(layout.safeInsets.right, layout.additionalInsets.right) + spacing
        let width = max(1.0, layout.size.width - left - right)
        let columns = max(2, Int((width + spacing) / 220.0))
        let cardWidth = floor((width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        let cardSize = CGSize(width: cardWidth, height: floor(cardWidth * 1.4))
        let top = layout.insets(options: [.statusBar]).top + 12.0
        let rows = (self.items.count + columns - 1) / columns
        let contentHeight = top + CGFloat(rows) * (cardSize.height + cardTitleHeight + 10.0) + self.controlsHeight(layout) + 16.0
        return (columns, cardSize, left, top, spacing, contentHeight)
    }

    private func controlsHeight(_ layout: ContainerViewLayout) -> CGFloat {
        return 44.0 + max(20.0, layout.intrinsicInsets.bottom)
    }

    /// In the scroll view's content.
    private func gridPose(_ item: Item, layout: ContainerViewLayout) -> CardPose {
        return self.gridPose(item, index: self.items.filter { $0 !== item && ($0.order < item.order) }.count, layout: layout)
    }

    private func gridPose(_ item: Item, index: Int, layout: ContainerViewLayout) -> CardPose {
        let metrics = self.gridMetrics(layout)
        let origin = CGPoint(
            x: metrics.left + CGFloat(index % metrics.columns) * (metrics.cardSize.width + metrics.spacing),
            y: metrics.top + CGFloat(index / metrics.columns) * (metrics.cardSize.height + cardTitleHeight + 10.0)
        )
        // Without the empty strip under the status bar.
        let crop = self.isFullscreen(item) ? (layout.statusBarHeight ?? 0.0) : self.sheetCrop(item, layout: layout)
        return CardPose(frame: CGRect(origin: origin, size: metrics.cardSize), crop: crop, cornerRadius: cardCornerRadius, chromeAlpha: 1.0)
    }

    private func gridPoseOnScreen(_ item: Item, layout: ContainerViewLayout) -> CardPose {
        var pose = self.gridPose(item, layout: layout)
        pose.frame.origin.y -= self.scrollView.contentOffset.y
        return pose
    }

    // MARK: The grid

    private func setGridVisibility(_ value: CGFloat, transition: ComponentTransition) {
        transition.setAlpha(view: self.scrollView, alpha: value)
        transition.setAlpha(view: self.controlsView, alpha: value)
        transition.setBlur(layer: self.scrollView.layer, radius: (1.0 - value) * 12.0)
        let scale = 0.92 + 0.08 * value
        transition.setTransform(view: self.scrollView, transform: CATransform3DMakeScale(scale, scale, 1.0))
    }

    private func updateContentSize(_ layout: ContainerViewLayout) {
        let contentSize = CGSize(width: layout.size.width, height: self.gridMetrics(layout).contentHeight)
        if self.scrollView.contentSize != contentSize {
            self.scrollView.contentSize = contentSize
        }
    }

    private func updateItemFrames(_ layout: ContainerViewLayout) {
        for item in self.items where item.card.superview === self.scrollView && item !== self.heldItem {
            item.card.apply(self.gridPose(item, layout: layout))
        }
    }

    private func updateControls(transition: ComponentTransition) {
        guard let layout = self.currentLayout else {
            return
        }
        let strings = self.presentationData.strings
        let left = max(layout.safeInsets.left, layout.additionalInsets.left) + 20.0
        let right = max(layout.safeInsets.right, layout.additionalInsets.right) + 20.0
        let size = CGSize(width: max(1.0, layout.size.width - left - right), height: 44.0)
        let _ = self.controls.update(
            transition: transition,
            component: AnyComponent(GlassControlPanelComponent(
                theme: self.presentationData.theme,
                leftItem: GlassControlPanelComponent.Item(
                    items: [GlassControlGroupComponent.Item(id: "new", content: .icon("Navigation/Add"), action: { [weak self] in
                        self?.newTabPressed()
                    }, accessibilityLabel: GGStrings.Interface.Tabs.newTab)],
                    background: .panel
                ),
                centralItem: GlassControlPanelComponent.Item(
                    items: [GlassControlGroupComponent.Item(id: "count", content: .text(GGStrings.Interface.Tabs.total(count: self.items.count)), action: { [weak self] in
                        self?.closeAllPressed()
                    })],
                    background: .panel
                ),
                rightItem: GlassControlPanelComponent.Item(
                    items: [GlassControlGroupComponent.Item(id: "done", content: .icon("Navigation/Done"), action: { [weak self] in
                        self?.donePressed()
                    }, accessibilityLabel: strings.Common_Done)],
                    background: .activeTint(inset: false)
                )
            )),
            environment: {},
            containerSize: size
        )
        if let view = self.controls.view {
            if view.superview == nil {
                self.controlsView.addSubview(view)
            }
            transition.setFrame(view: view, frame: CGRect(origin: CGPoint(x: left, y: layout.size.height - self.controlsHeight(layout)), size: size))
        }
    }

    private func updateStatusBarStyle() {
        let style: StatusBarStyle
        if self.isExpanded {
            style = self.presentationData.theme.overallDarkAppearance ? .White : .Black
        } else {
            style = .Ignore
        }
        if self.statusBarStyle != style {
            self.statusBarStyle = style
            DispatchQueue.main.async { [weak self] in
                self?.statusBarStyleUpdated?()
            }
        }
    }

    private func setExpanded(_ value: Bool) {
        if !value {
            self.releaseHeldItem(animated: false)
        }
        self.isExpanded = value
        self.view.accessibilityViewIsModal = value
        self.updateStatusBarStyle()
    }

    /// `item` is in the middle of the screen, as far as the grid scrolls.
    private func prepareGrid(_ layout: ContainerViewLayout, showing item: Item?) {
        for item in self.items {
            item.card.update(icon: item.controller.minimizedIcon)
        }
        self.updateContentSize(layout)
        var contentOffset: CGFloat = 0.0
        if let item {
            contentOffset = floor(self.gridPose(item, layout: layout).frame.midY - layout.size.height * 0.5)
        }
        self.scrollView.contentOffset = CGPoint(x: 0.0, y: max(0.0, min(contentOffset, self.scrollView.contentSize.height - layout.size.height)))
        self.updateItemFrames(layout)
        self.updateControls(transition: .immediate)
    }

    /// The grid over the current screen.
    public func expand() {
        guard !self.items.isEmpty, !self.isExpanded, !self.isInFlight, let layout = self.currentLayout else {
            return
        }
        self.returnItem = nil
        self.prepareGrid(layout, showing: self.items.last)
        self.setExpanded(true)
        let transition: ComponentTransition = .spring(duration: 0.4)
        ComponentTransition.easeInOut(duration: 0.2).setAlpha(view: self.backgroundView, alpha: 1.0)
        self.setGridVisibility(1.0, transition: transition)
    }

    public func collapse() {
        guard self.isExpanded else {
            return
        }
        if self.interactiveItem != nil {
            self.ggFinishInteractiveCard(commit: true)
        }
        self.returnItem = nil
        self.setExpanded(false)
        ComponentTransition.easeInOut(duration: 0.25).setAlpha(view: self.backgroundView, alpha: 0.0)
        self.setGridVisibility(0.0, transition: .easeInOut(duration: 0.25))
    }

    private func donePressed() {
        guard self.isExpanded, !self.isInFlight else {
            return
        }
        if let returnItem = self.returnItem, !returnItem.isRemoved {
            self.performMaximize(returnItem)
        } else {
            self.collapse()
        }
    }

    private func newTabPressed() {
        guard self.isExpanded, !self.isInFlight, let navigationController = self.navigationController else {
            return
        }
        GGNavigationHooks.showRootForNewTab?(navigationController)
        self.collapse()
    }

    // MARK: Adding

    public func addController(_ viewController: MinimizableController, topEdgeOffset: CGFloat?, beforeMaximize: @escaping (NavigationController, @escaping () -> Void) -> Void, transition: ContainedViewLayoutTransition) {
        let layout = self.currentLayout
        let card = CardView(naturalSize: layout?.size ?? CGSize(width: 1.0, height: 1.0))
        let item = Item(controller: viewController, topEdgeOffset: topEdgeOffset, beforeMaximize: beforeMaximize, card: card)
        card.update(theme: self.presentationData.theme, strings: self.presentationData.strings)
        card.update(icon: viewController.minimizedIcon)
        card.tapped = { [weak self, weak item] in
            guard let self, let item, self.isExpanded, !self.isInFlight, !item.isRemoved else {
                return
            }
            self.performMaximize(item)
        }
        card.closeTapped = { [weak self, weak item] in
            guard let self, let item, self.isExpanded, !self.isInFlight, !item.isRemoved else {
                return
            }
            self.requestClose(item)
        }
        card.held = { [weak self, weak item] recognizer in
            if let self, let item {
                self.holdChanged(item, recognizer: recognizer)
            }
        }
        item.titleDisposable.set((viewController.titleSignal
        |> deliverOnMainQueue).start(next: { [weak card] title in
            card?.update(title: title)
        }))
        // An icon that is loaded for the tab.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak item] in
            if let item {
                item.card.update(icon: item.controller.minimizedIcon)
            }
        }
        self.items.append(item)

        card.setPicture(viewController.displayNode.view)
        guard let layout else {
            self.scrollView.addSubview(card)
            self.takePicture(item, after: 0.0)
            return
        }

        if let request = GGNavigationHooks.minimizedListRequest, !self.isExpanded, !self.isInFlight {
            self.returnItem = nil
            self.prepareGrid(layout, showing: item)
            self.backgroundView.alpha = self.isFullscreen(item) ? 1.0 : 0.0
            self.flightView.addSubview(card)
            card.apply(self.startPose(item, layout: layout))
            self.setExpanded(true)
            switch request {
            case .open:
                self.land(item, layout: layout)
            case .interactive:
                self.returnItem = item
                self.interactiveItem = item
                self.isInFlight = true
            }
        } else if transition.isAnimated && !self.isExpanded {
            // Out of sight: the list is opened when it is asked for.
            self.flightView.addSubview(card)
            card.apply(self.startPose(item, layout: layout))
            UIView.animate(withDuration: 0.4, delay: 0.0, usingSpringWithDamping: 1.0, initialSpringVelocity: 0.0, options: [], animations: {
                card.apply(self.hiddenPose(item, layout: layout))
            }, completion: { [weak self, weak item] _ in
                guard let self, let item, !item.isRemoved, item.card.superview === self.flightView, !self.isInFlight else {
                    return
                }
                self.placeInGrid(item)
            })
            self.takePicture(item, after: 0.45)
        } else {
            self.scrollView.addSubview(card)
            self.updateContentSize(layout)
            self.updateItemFrames(layout)
            self.updateControls(transition: .immediate)
            self.takePicture(item, after: item.isStack ? 0.0 : 0.45)
        }
    }

    private func placeInGrid(_ item: Item) {
        self.scrollView.addSubview(item.card)
        if let layout = self.currentLayout {
            self.updateContentSize(layout)
            item.card.apply(self.gridPose(item, layout: layout))
        }
    }

    /// Until then the card holds the screen's own view: a web page draws its picture from it.
    private func takePicture(_ item: Item, after delay: Double) {
        let take: () -> Void = { [weak item] in
            guard let item, !item.isRemoved, let view = item.controller.makeContentSnapshotView() else {
                return
            }
            item.card.setPicture(view)
        }
        if delay == 0.0 {
            take()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: take)
        }
    }

    /// From where the card is to its place in the grid, which opens around it.
    private func land(_ item: Item, layout: ContainerViewLayout) {
        self.isInFlight = true
        ComponentTransition.easeInOut(duration: 0.2).setAlpha(view: self.backgroundView, alpha: 1.0)
        self.setGridVisibility(1.0, transition: .spring(duration: 0.4))
        UIView.animate(withDuration: 0.45, delay: 0.0, usingSpringWithDamping: 0.88, initialSpringVelocity: 0.0, options: [], animations: {
            item.card.apply(self.gridPoseOnScreen(item, layout: layout))
        }, completion: { [weak self, weak item] _ in
            guard let self else {
                return
            }
            self.isInFlight = false
            if self.isExpanded {
                self.scrollView.layer.filters = nil
            }
            guard let item, !item.isRemoved else {
                return
            }
            self.placeInGrid(item)
            self.takePicture(item, after: 0.0)
            UIAccessibility.post(notification: .screenChanged, argument: item.card)
        })
    }

    // MARK: Following the finger

    /// The card of the last `.interactive` request: `start` is where the finger was on the screen, `translation` how far
    /// it has moved. The screen shrinks as the finger goes up and stays under it.
    public func ggMoveInteractiveCard(start: CGPoint, translation: CGPoint) {
        guard let item = self.interactiveItem, let layout = self.currentLayout else {
            return
        }
        let height = layout.size.height
        let progress = max(0.0, -translation.y) / max(1.0, height)
        // Slower towards the size of the previews.
        let scale = 0.4 + 0.6 * exp(-progress * 2.4)
        let size = CGSize(width: layout.size.width * scale, height: height * scale)
        let bottom = start.y + min(0.0, translation.y) + (height - start.y) * scale
        let center = layout.size.width * 0.5 + translation.x * (1.0 - scale) / 0.6
        let fraction = min(1.0, (1.0 - scale) / 0.35)
        item.card.apply(CardPose(
            frame: CGRect(x: center - size.width * 0.5, y: bottom - size.height, width: size.width, height: size.height),
            crop: 0.0,
            cornerRadius: layout.screenCornerRadii.topLeft * (1.0 - fraction) + 24.0 * fraction,
            chromeAlpha: 0.0
        ))
        self.setGridVisibility(fraction, transition: .immediate)
    }

    /// `commit`: the card goes to its place in the grid. Otherwise its screen comes back.
    public func ggFinishInteractiveCard(commit: Bool) {
        guard let item = self.interactiveItem, let layout = self.currentLayout else {
            return
        }
        self.interactiveItem = nil
        self.isInFlight = false
        if commit {
            self.land(item, layout: layout)
        } else {
            self.performMaximize(item)
        }
    }

    // MARK: Moving a card to another place

    private func holdChanged(_ item: Item, recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            guard self.isExpanded, !self.isInFlight, self.heldItem == nil, !item.isRemoved, item.card.superview === self.scrollView else {
                return
            }
            self.heldItem = item
            // Nothing else in the grid takes touches until the card is let go.
            self.isInFlight = true
            self.heldPoint = recognizer.location(in: self.view)
            let center = self.scrollView.convert(item.card.center, to: self.view)
            self.heldOffset = CGPoint(x: center.x - self.heldPoint.x, y: center.y - self.heldPoint.y)
            self.scrollView.bringSubviewToFront(item.card)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            UIView.animate(withDuration: 0.25, delay: 0.0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.0, options: [], animations: {
                item.card.setLifted(true)
            })
            let link = CADisplayLink(target: GGDisplayLinkTarget({ [weak self] in
                self?.scrollUnderHeldItem()
            }), selector: #selector(GGDisplayLinkTarget.tick))
            link.add(to: .main, forMode: .common)
            self.heldScrollLink = link
        case .changed:
            if self.heldItem === item {
                self.heldPoint = recognizer.location(in: self.view)
                self.moveHeldItem()
            }
        case .ended, .cancelled, .failed:
            if self.heldItem === item {
                self.releaseHeldItem(animated: true)
            }
        default:
            break
        }
    }

    private func moveHeldItem() {
        guard let item = self.heldItem, let layout = self.currentLayout else {
            return
        }
        let center = self.view.convert(CGPoint(x: self.heldPoint.x + self.heldOffset.x, y: self.heldPoint.y + self.heldOffset.y), to: self.scrollView)
        item.card.center = center

        var sorted = self.items.sorted(by: { $0.order < $1.order })
        guard let index = sorted.firstIndex(where: { $0 === item }) else {
            return
        }
        func distance(_ index: Int) -> CGFloat {
            let frame = self.gridPose(item, index: index, layout: layout).frame
            return hypot(frame.midX - center.x, frame.midY - center.y)
        }
        guard let target = sorted.indices.min(by: { distance($0) < distance($1) }), target != index, distance(target) + 10.0 < distance(index) else {
            return
        }
        // The same numbers, given out anew.
        let orders = sorted.map { $0.order }
        sorted.remove(at: index)
        sorted.insert(item, at: target)
        for (other, order) in zip(sorted, orders) {
            other.order = order
            GGTabOrder.set(order, for: other.controller)
        }
        UISelectionFeedbackGenerator().selectionChanged()
        UIView.animate(withDuration: 0.35, delay: 0.0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0.0, options: [.allowUserInteraction, .beginFromCurrentState], animations: {
            self.updateItemFrames(layout)
        })
    }

    /// The grid scrolls while the card is held at its top or bottom.
    private func scrollUnderHeldItem() {
        guard self.heldItem != nil, let layout = self.currentLayout else {
            return
        }
        let top = layout.insets(options: [.statusBar]).top + 70.0
        let bottom = layout.size.height - self.controlsHeight(layout) - 50.0
        var speed: CGFloat = 0.0
        if self.heldPoint.y < top {
            speed = -min(1.0, (top - self.heldPoint.y) / 70.0)
        } else if self.heldPoint.y > bottom {
            speed = min(1.0, (self.heldPoint.y - bottom) / 70.0)
        }
        let maxOffset = max(0.0, self.scrollView.contentSize.height - layout.size.height)
        let offset = max(0.0, min(maxOffset, self.scrollView.contentOffset.y + speed * 10.0))
        if speed != 0.0 && offset != self.scrollView.contentOffset.y {
            self.scrollView.contentOffset.y = offset
            self.moveHeldItem()
        }
    }

    private func releaseHeldItem(animated: Bool) {
        guard let item = self.heldItem else {
            return
        }
        self.heldItem = nil
        self.heldScrollLink?.invalidate()
        self.heldScrollLink = nil
        self.isInFlight = false
        let place: () -> Void = {
            item.card.setLifted(false)
            if let layout = self.currentLayout {
                item.card.apply(self.gridPose(item, layout: layout))
            }
        }
        if animated {
            UIView.animate(withDuration: 0.35, delay: 0.0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0.0, options: [.allowUserInteraction], animations: place)
        } else {
            item.card.layer.removeAllAnimations()
            place()
        }
    }

    // MARK: Opening a card

    private func performMaximize(_ item: Item) {
        guard let navigationController = self.navigationController else {
            return
        }
        let controller = item.controller
        item.beforeMaximize(navigationController, { [weak navigationController] in
            navigationController?.maximizeViewController(controller, animated: true)
        })
    }

    public func maximizeController(_ viewController: MinimizableController, animated: Bool, completion: @escaping (Bool) -> Void) {
        guard let item = self.items.first(where: { $0.controller === viewController }) else {
            completion(self.items.isEmpty)
            return
        }
        guard animated, let layout = self.currentLayout else {
            self.forget(item)
            item.card.removeFromSuperview()
            completion(self.items.isEmpty)
            return
        }
        self.releaseHeldItem(animated: false)
        let card = item.card
        if card.superview !== self.flightView || !self.isExpanded {
            // Without the grid it comes from where it went.
            let pose = self.isExpanded ? self.gridPoseOnScreen(item, layout: layout) : self.hiddenPose(item, layout: layout)
            card.layer.removeAllAnimations()
            self.flightView.addSubview(card)
            card.apply(pose)
        }
        self.items.removeAll(where: { $0 === item })
        item.isRemoved = true
        self.interactiveItem = nil
        self.returnItem = nil
        self.isInFlight = true
        self.setExpanded(false)
        self.setGridVisibility(0.0, transition: .easeInOut(duration: 0.25))
        if !item.isStack {
            // The screen under a sheet shows above it.
            ComponentTransition.easeInOut(duration: 0.25).setAlpha(view: self.backgroundView, alpha: 0.0)
        }
        UIView.animate(withDuration: 0.42, delay: 0.0, usingSpringWithDamping: 0.95, initialSpringVelocity: 0.0, options: [], animations: {
            card.apply(self.fullPose(item, layout: layout))
        }, completion: { _ in
            self.isInFlight = false
            let screenView = item.controller.displayNode.view
            if !item.isStack, let picture = card.picture, picture !== screenView {
                let pictureView = ReturnedPictureView(frame: CGRect(origin: CGPoint(), size: picture.bounds.size))
                pictureView.layer.allowsGroupOpacity = true
                picture.frame.origin = CGPoint()
                pictureView.addSubview(picture)
                screenView.addSubview(pictureView)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    UIView.animate(withDuration: 0.25, animations: {
                        pictureView.alpha = 0.0
                    }, completion: { _ in
                        pictureView.removeFromSuperview()
                    })
                }
            }
            completion(self.items.isEmpty)
            self.backgroundView.alpha = 0.0
            card.removeFromSuperview()
        })
    }

    // MARK: Closing

    private func forget(_ item: Item) {
        if self.heldItem === item {
            self.releaseHeldItem(animated: false)
        }
        item.isRemoved = true
        self.items.removeAll(where: { $0 === item })
        if self.interactiveItem === item {
            self.interactiveItem = nil
            self.isInFlight = false
        }
    }

    private func presentAlert(text: String, actionTitle: String, action: @escaping () -> Void) {
        let presentationData = self.presentationData
        let alertController = AlertScreen(
            text: text,
            actions: [
                .init(title: presentationData.strings.Common_Cancel),
                .init(title: actionTitle, type: .defaultDestructive, action: action)
            ],
            updatedPresentationData: (initial: presentationData, signal: .single(presentationData))
        )
        self.navigationController?.presentOverlay(controller: alertController, inGlobal: false, blockInteraction: false)
    }

    private func requestClose(_ item: Item) {
        if item.controller.shouldDismissImmediately() {
            self.close(item)
        } else {
            self.presentAlert(text: self.presentationData.strings.WebApp_CloseConfirmation, actionTitle: self.presentationData.strings.WebApp_CloseAnyway, action: { [weak self, weak item] in
                if let self, let item, !item.isRemoved {
                    self.close(item)
                }
            })
        }
    }

    private func close(_ item: Item) {
        self.forget(item)
        let card = item.card
        self.scrollView.sendSubviewToBack(card)
        UIView.animate(withDuration: 0.25, animations: {
            card.alpha = 0.0
            card.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
        }, completion: { _ in
            card.removeFromSuperview()
        })
        if self.items.isEmpty {
            self.dismissEmpty()
            return
        }
        guard let layout = self.currentLayout else {
            return
        }
        UIView.animate(withDuration: 0.4, delay: 0.0, usingSpringWithDamping: 1.0, initialSpringVelocity: 0.0, options: [.allowUserInteraction], animations: {
            for other in self.items where other.card.superview === self.scrollView && other !== self.heldItem {
                other.card.apply(self.gridPose(other, layout: layout))
            }
            let contentHeight = self.gridMetrics(layout).contentHeight
            self.scrollView.contentSize = CGSize(width: layout.size.width, height: contentHeight)
            let maxOffset = max(0.0, contentHeight - layout.size.height)
            if self.scrollView.contentOffset.y > maxOffset {
                self.scrollView.contentOffset.y = maxOffset
            }
        })
        self.updateControls(transition: .spring(duration: 0.4))
    }

    /// Nothing is left: the container goes, with the grid if that is open.
    private func dismissEmpty() {
        self.returnItem = nil
        self.setExpanded(false)
        self.willDismiss?(self)
        ComponentTransition.easeInOut(duration: 0.3).setAlpha(view: self.backgroundView, alpha: 0.0)
        self.setGridVisibility(0.0, transition: .easeInOut(duration: 0.3))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            self.didDismiss?(self)
        }
    }

    private func closeAllPressed() {
        guard self.isExpanded, !self.isInFlight, !self.items.isEmpty else {
            return
        }
        let strings = self.presentationData.strings
        self.presentAlert(text: strings.WebApp_Minimized_CloseAllTitle, actionTitle: strings.WebApp_Minimized_CloseAll(Int32(self.items.count)), action: { [weak self] in
            guard let self, self.isExpanded, !self.isInFlight else {
                return
            }
            for item in self.items {
                self.forget(item)
            }
            self.dismissEmpty()
        })
    }

    public func removeController(_ viewController: MinimizableController) {
        guard let item = self.items.first(where: { $0.controller === viewController }) else {
            return
        }
        self.close(item)
    }

    public func dismissAll(completion: @escaping () -> Void) {
        for item in self.items {
            self.forget(item)
        }
        self.setExpanded(false)
        ComponentTransition.easeInOut(duration: 0.3).setAlpha(view: self.backgroundView, alpha: 0.0)
        self.setGridVisibility(0.0, transition: .easeInOut(duration: 0.3))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: completion)
    }

    // MARK: Layout

    public func updateLayout(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        let previousSize = self.validLayout?.size
        self.validLayout = layout
        let bounds = CGRect(origin: CGPoint(), size: layout.size)
        self.backgroundView.frame = bounds
        self.controlsView.frame = bounds
        self.flightView.frame = bounds
        // Not `frame`: the closed grid is scaled down.
        self.scrollView.bounds.size = bounds.size
        self.scrollView.center = CGPoint(x: bounds.midX, y: bounds.midY)
        if previousSize != layout.size {
            self.updateContentSize(layout)
            self.updateItemFrames(layout)
            self.scrollView.contentOffset.y = max(0.0, min(self.scrollView.contentOffset.y, self.scrollView.contentSize.height - layout.size.height))
        }
        self.updateControls(transition: .immediate)
    }

    public func collapsedHeight(layout: ContainerViewLayout) -> CGFloat {
        return 0.0
    }
}
