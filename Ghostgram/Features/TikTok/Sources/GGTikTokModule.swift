import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import AccountContext
import GGCore
import GGHooks
import GGSettingsUI
import GGExtrasHooks

enum GGTikTokSettings {
    /// «Скачивать видео из TikTok»: a TikTok link sent to a chat downloads the post without the
    /// watermark; a link in any message gets «Скачать без водяного знака» in its menu.
    static let isEnabled = GGSetting<Bool>("tikTok.isEnabled", default: false)
    /// A link sent from the composer is followed by the video itself, sent to the same chat as soon as it
    /// is downloaded (owner 2026-11-09: «скачивались сразу видео и отправлялись»).
    static let autoSend = GGSetting<Bool>("tikTok.autoSend", default: true)
    /// The downloaded post is also added to Photos (owner 2026-11-09: «и не отправлялись в фото»: off by
    /// default). «Скачать без водяного знака» from a link's menu always adds it: that is what it is for.
    static let saveToPhotos = GGSetting<Bool>("tikTok.saveToPhotos", default: false)
    /// Mirror domains whose links are read as TikTok's (`tnktok.com`…): see `GGTikTokLinks.mirrorDomains`.
    static let mirrors = GGSetting<[String]>("tikTok.mirrorDomains", default: GGTikTokLinks.defaultTikTokMirrors)

    static func declare() {
        let _ = GGTikTokSettings.isEnabled
        let _ = GGTikTokSettings.autoSend
        let _ = GGTikTokSettings.saveToPhotos
        let _ = GGTikTokSettings.mirrors
        GGInstagramSettings.declare()
    }

    static func mirrorDomains(for source: GGPostSource) -> GGSetting<[String]> {
        switch source {
        case .tikTok:
            return GGTikTokSettings.mirrors
        case .instagram:
            return GGInstagramSettings.mirrors
        }
    }

    static func isEnabled(for source: GGPostSource) -> Bool {
        switch source {
        case .tikTok:
            return GGTikTokSettings.isEnabled.value
        case .instagram:
            return GGInstagramSettings.isEnabled.value
        }
    }

    static func autoSends(for source: GGPostSource) -> Bool {
        switch source {
        case .tikTok:
            return GGTikTokSettings.autoSend.value
        case .instagram:
            return GGInstagramSettings.autoSend.value
        }
    }

    static func savesToPhotos(for source: GGPostSource) -> Bool {
        switch source {
        case .tikTok:
            return GGTikTokSettings.saveToPhotos.value
        case .instagram:
            return GGInstagramSettings.saveToPhotos.value
        }
    }

    /// The sites whose download is on.
    static var enabledSources: Set<GGPostSource> {
        var result = Set<GGPostSource>()
        if GGTikTokSettings.isEnabled.value {
            result.insert(.tikTok)
        }
        if GGInstagramSettings.isEnabled.value {
            result.insert(.instagram)
        }
        return result
    }
}

/// The same three switches for Instagram Reels and posts (owner 2026-12-20), with the same defaults.
enum GGInstagramSettings {
    /// «Скачивать видео из Instagram»: a Reel or post link sent to a chat downloads its video (or photos);
    /// a link in any message gets «Скачать из Instagram» in its menu.
    static let isEnabled = GGSetting<Bool>("instagram.isEnabled", default: false)
    static let autoSend = GGSetting<Bool>("instagram.autoSend", default: true)
    static let saveToPhotos = GGSetting<Bool>("instagram.saveToPhotos", default: false)
    /// Mirror domains whose links are read as Instagram's (`kkinstagram.com`…).
    static let mirrors = GGSetting<[String]>("instagram.mirrorDomains", default: GGTikTokLinks.defaultInstagramMirrors)

    static func declare() {
        let _ = GGInstagramSettings.isEnabled
        let _ = GGInstagramSettings.autoSend
        let _ = GGInstagramSettings.saveToPhotos
        let _ = GGInstagramSettings.mirrors
    }
}

/// Entry point of the GGTikTok feature module: downloading TikTok and Instagram posts by link.
public enum GGTikTokModule {
    /// Declares settings, menu rows and hook handlers. Called once on the main thread from
    /// `GGFeatures.registerAll()`, before `GGHookRegistry.freeze()`.
    public static func register() {
        assert(Thread.isMainThread)
        GGTikTokSettings.declare()
        GGTikTokLinks.mirrorDomains = { source in
            return GGTikTokSettings.mirrorDomains(for: source).value
        }
        GGTikTokMenu.register()
        GGTikTokDownloads.shared.removeStaleFiles()

        // A link sent from the composer. With «Отправлять видео в чат» the send is taken over (owner
        // 2026-11-09: «ссылка должна перехватываться и сразу отправляться видео»): the composer is cleared and
        // the video goes in the message's place, with the rest of its text as the caption and its reply; if
        // the post cannot be downloaded, the message goes as written. Without it the link is sent as usual and
        // the post only downloads. Edits are never touched. Early, so a feature that rewrites the text first
        // (translation) does not hide the link.
        GGChatScreenHooks.willSendText.register({ request, _ in
            let enabled = GGTikTokSettings.enabledSources
            guard !enabled.isEmpty, !request.isEditing else {
                return false
            }
            let text = request.state.inputText.string
            if !GGTikTokLinks.mayContainLinks(text, sources: enabled) {
                return false
            }
            let links = GGTikTokLinks.links(in: text, sources: enabled)
            if links.isEmpty {
                return false
            }
            // The sites whose links take the message's place; the others' links only download.
            let replacing = enabled.filter { GGTikTokSettings.autoSends(for: $0) }
            let replacingLinks = links.filter { replacing.contains($0.source) }
            let downloadOnly = links.filter { !replacing.contains($0.source) }
            guard !replacingLinks.isEmpty, let peerId = request.chatLocation.peerId else {
                GGTikTokDownloads.shared.start(links: links, context: request.context, peerId: request.chatLocation.peerId, threadId: request.chatLocation.threadId)
                return false
            }
            if !downloadOnly.isEmpty {
                GGTikTokDownloads.shared.start(links: downloadOnly, context: request.context, peerId: peerId, threadId: request.chatLocation.threadId)
            }
            let caption = GGTikTokLinks.removingLinks(from: text, sources: replacing)
            request.replace(ChatTextInputState())
            request.clearReply()
            GGTikTokDownloads.shared.startInPlaceOfMessage(links: replacingLinks, text: text, caption: caption, context: request.context, peerId: peerId, threadId: request.chatLocation.threadId, replyToMessageId: request.replyToMessageId)
            return true
        }, order: -1000)

        // Any link's long-press menu.
        GGExtrasUIHooks.linkActions.register({ link in
            guard let tikTokLink = GGTikTokLinks.link(fromString: link.url), GGTikTokSettings.isEnabled(for: tikTokLink.source) else {
                return []
            }
            let context = link.context
            // A link in a message (owner 2026-12-21: «send video with reply to original message with link»):
            // the post goes to that chat as a reply to the message, the same «Видео вместо ссылки» job.
            if let messageId = link.messageId {
                return [
                    GGExtrasLinkAction(title: GGStrings.TikTok.Link.replyWithVideo, iconName: "Chat/Context Menu/Reply", action: {
                        GGTikTokDownloads.shared.startAsReply(link: tikTokLink, context: context, messageId: messageId, threadId: link.threadId)
                    })
                ]
            }
            let title: String
            switch tikTokLink.source {
            case .tikTok:
                title = GGStrings.TikTok.Link.download
            case .instagram:
                title = GGStrings.Instagram.Link.download
            }
            return [
                GGExtrasLinkAction(title: title, iconName: "Chat/Context Menu/Download", action: {
                    let chat = ggTikTokTopChat(context: context)
                    GGTikTokDownloads.shared.start(link: tikTokLink, context: context, peerId: chat?.peerId, threadId: chat?.threadId)
                })
            ]
        })

        // The strip under the chat's pinned panel.
        GGChatScreenHooks.overlays.register({ screen in
            guard !GGTikTokSettings.enabledSources.isEmpty, !screen.isPreview, screen.chatLocation.peerId != nil else {
                return []
            }
            return [GGTikTokStrip(screen: screen)]
        }, order: 600)
    }
}

/// The chat on top of the account's stack (a link menu does not say which chat it was opened in).
func ggTikTokTopChat(context: AccountContext) -> ChatLocation? {
    guard let navigationController = context.sharedContext.mainWindow?.viewController as? NavigationController else {
        return nil
    }
    for controller in navigationController.viewControllers.reversed() {
        if let chat = controller as? ChatController {
            return chat.chatLocation
        }
    }
    return nil
}

enum GGTikTokMenu {
    static let section = GGMenuSectionID("tikTok.main")
    static let instagramSection = GGMenuSectionID("instagram.main")
    static let tikTokMirrorsTab = GGMenuTabID("tikTok.mirrors")
    static let instagramMirrorsTab = GGMenuTabID("instagram.mirrors")

    private static func registerMirrors(source: GGPostSource, tab: GGMenuTabID, section: GGMenuSectionID, id: String, isVisible: @escaping (GGMenuContext) -> Bool) {
        GGMenuRegistry.register(tab: GGMenuTabDescriptor(id: tab, parent: .tab(.mediaDownloads), title: { GGStrings.TikTok.Mirrors.title }, makeScreen: { context in
            return ggMakeTikTokMirrorsScreen(menuContext: context, source: source)
        }, searchKeywords: { [GGStrings.TikTok.Mirrors.keywords] }))
        GGMenuRegistry.register(GGMenuRow(id: id, section: section, order: 400, title: { GGStrings.TikTok.Mirrors.title }, subtitle: { GGStrings.TikTok.Mirrors.info }, kind: .tab(tab), isVisible: isVisible, label: { _ in
            return "\(GGTikTokSettings.mirrorDomains(for: source).value.count)"
        }))
    }

    static func register() {
        GGMenuRegistry.register(section: GGMenuSectionDescriptor(id: GGTikTokMenu.section, screen: .tab(.mediaDownloads), order: 350, header: { GGStrings.TikTok.Menu.header }, footer: { _ in GGStrings.TikTok.Menu.footer }))
        GGMenuRegistry.register(GGMenuRow(
            id: "tikTok.isEnabled",
            section: GGTikTokMenu.section,
            order: 100,
            title: { GGStrings.TikTok.Menu.enable },
            subtitle: { GGStrings.TikTok.Menu.enableInfo },
            kind: .toggle(.global(GGTikTokSettings.isEnabled)),
            searchKeywords: { [GGStrings.TikTok.Menu.keywords] }
        ))
        let isEnabled: (GGMenuContext) -> Bool = { _ in GGTikTokSettings.isEnabled.value }
        GGMenuRegistry.register(GGMenuRow(
            id: "tikTok.autoSend",
            section: GGTikTokMenu.section,
            order: 200,
            title: { GGStrings.TikTok.Menu.autoSend },
            subtitle: { GGStrings.TikTok.Menu.autoSendInfo },
            kind: .toggle(.global(GGTikTokSettings.autoSend)),
            isVisible: isEnabled
        ))
        GGMenuRegistry.register(GGMenuRow(
            id: "tikTok.saveToPhotos",
            section: GGTikTokMenu.section,
            order: 300,
            title: { GGStrings.TikTok.Menu.saveToPhotos },
            subtitle: { GGStrings.TikTok.Menu.saveToPhotosInfo },
            kind: .toggle(.global(GGTikTokSettings.saveToPhotos)),
            isVisible: isEnabled
        ))
        GGTikTokMenu.registerMirrors(source: .tikTok, tab: GGTikTokMenu.tikTokMirrorsTab, section: GGTikTokMenu.section, id: "tikTok.mirrors", isVisible: isEnabled)

        GGMenuRegistry.register(section: GGMenuSectionDescriptor(id: GGTikTokMenu.instagramSection, screen: .tab(.mediaDownloads), order: 360, header: { GGStrings.Instagram.Menu.header }, footer: { _ in GGStrings.Instagram.Menu.footer }))
        GGMenuRegistry.register(GGMenuRow(
            id: "instagram.isEnabled",
            section: GGTikTokMenu.instagramSection,
            order: 100,
            title: { GGStrings.Instagram.Menu.enable },
            subtitle: { GGStrings.Instagram.Menu.enableInfo },
            kind: .toggle(.global(GGInstagramSettings.isEnabled)),
            searchKeywords: { [GGStrings.Instagram.Menu.keywords] }
        ))
        let isInstagramEnabled: (GGMenuContext) -> Bool = { _ in GGInstagramSettings.isEnabled.value }
        GGMenuRegistry.register(GGMenuRow(
            id: "instagram.autoSend",
            section: GGTikTokMenu.instagramSection,
            order: 200,
            title: { GGStrings.TikTok.Menu.autoSend },
            subtitle: { GGStrings.TikTok.Menu.autoSendInfo },
            kind: .toggle(.global(GGInstagramSettings.autoSend)),
            isVisible: isInstagramEnabled
        ))
        GGMenuRegistry.register(GGMenuRow(
            id: "instagram.saveToPhotos",
            section: GGTikTokMenu.instagramSection,
            order: 300,
            title: { GGStrings.TikTok.Menu.saveToPhotos },
            subtitle: { GGStrings.TikTok.Menu.saveToPhotosInfo },
            kind: .toggle(.global(GGInstagramSettings.saveToPhotos)),
            isVisible: isInstagramEnabled
        ))
        GGTikTokMenu.registerMirrors(source: .instagram, tab: GGTikTokMenu.instagramMirrorsTab, section: GGTikTokMenu.instagramSection, id: "instagram.mirrors", isVisible: isInstagramEnabled)
    }
}
