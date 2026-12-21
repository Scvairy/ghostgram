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
import GGFeaturesShared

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

    static func declare() {
        let _ = GGTikTokSettings.isEnabled
        let _ = GGTikTokSettings.autoSend
        let _ = GGTikTokSettings.saveToPhotos
        GGInstagramSettings.declare()
        GGXSettings.declare()
    }

    /// The site's mirror list (shared with «Open in …», `GGExtrasSettings`).
    static func mirrorDomains(for source: GGPostSource) -> GGSetting<[String]> {
        switch source {
        case .tikTok:
            return GGExtrasSettings.tikTokMirrors
        case .instagram:
            return GGExtrasSettings.instagramMirrors
        case .x:
            return GGExtrasSettings.xMirrors
        }
    }

    static func isEnabled(for source: GGPostSource) -> Bool {
        switch source {
        case .tikTok:
            return GGTikTokSettings.isEnabled.value
        case .instagram:
            return GGInstagramSettings.isEnabled.value
        case .x:
            return GGXSettings.isEnabled.value
        }
    }

    static func autoSends(for source: GGPostSource) -> Bool {
        switch source {
        case .tikTok:
            return GGTikTokSettings.autoSend.value
        case .instagram:
            return GGInstagramSettings.autoSend.value
        case .x:
            return GGXSettings.autoSend.value
        }
    }

    static func savesToPhotos(for source: GGPostSource) -> Bool {
        switch source {
        case .tikTok:
            return GGTikTokSettings.saveToPhotos.value
        case .instagram:
            return GGInstagramSettings.saveToPhotos.value
        case .x:
            return GGXSettings.saveToPhotos.value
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
        if GGXSettings.isEnabled.value {
            result.insert(.x)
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

    static func declare() {
        let _ = GGInstagramSettings.isEnabled
        let _ = GGInstagramSettings.autoSend
        let _ = GGInstagramSettings.saveToPhotos
    }
}

/// The same three switches for X posts (owner 2026-12-21), with the same defaults.
enum GGXSettings {
    static let isEnabled = GGSetting<Bool>("x.isEnabled", default: false)
    static let autoSend = GGSetting<Bool>("x.autoSend", default: true)
    static let saveToPhotos = GGSetting<Bool>("x.saveToPhotos", default: false)

    static func declare() {
        let _ = GGXSettings.isEnabled
        let _ = GGXSettings.autoSend
        let _ = GGXSettings.saveToPhotos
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
            case .x:
                title = GGStrings.X.Link.download
            }
            return [
                GGExtrasLinkAction(title: title, iconName: "Chat/Context Menu/Download", action: {
                    let chat = ggTikTokTopChat(context: context)
                    GGTikTokDownloads.shared.start(link: tikTokLink, context: context, peerId: chat?.peerId, threadId: chat?.threadId)
                })
            ]
        })

        // «Open in TikTok / Instagram» (GGExtrasSettings) for a short link: the post is known only after its
        // redirect, so the site itself is asked (the same client as the downloads: no cookies, Telegram's
        // proxy), then the app opens; if that fails, the link opens as it is.
        GGExtrasUIHooks.shortAppLink.register({ url, context in
            guard let link = GGTikTokLinks.link(from: url) else {
                return false
            }
            let shortURL: URL
            switch link {
            case let .short(value), let .instagramShare(value):
                shortURL = value
            case .item, .instagram, .tweet:
                return false
            }
            let source = link.source
            let bindings = context.sharedContext.applicationBindings
            let scheme = source == .tikTok ? GGAppLinks.tikTokScheme : "instagram"
            guard bindings.canOpenUrl(scheme + "://"), let client = GGTikTokClient.make(source: source) else {
                return false
            }
            client.resolveShortLink(shortURL, completion: { result in
                Queue.mainQueue().async {
                    client.finish()
                    var deepLink: URL?
                    if case let .success(finalURL) = result {
                        var postURL: URL?
                        switch source {
                        case .tikTok:
                            postURL = GGTikTokLinks.itemId(in: finalURL).flatMap { URL(string: "https://www.tiktok.com/@_/video/" + $0) }
                        case .instagram:
                            postURL = GGTikTokLinks.instagramShortcode(in: finalURL).flatMap { URL(string: "https://www.instagram.com/p/" + $0 + "/") }
                        case .x:
                            postURL = nil
                        }
                        deepLink = postURL.flatMap { GGAppLinks.deepLink(for: $0, youtube: false, twitter: false, instagram: source == .instagram, tikTok: source == .tikTok) }
                    }
                    if let deepLink, bindings.canOpenUrl(deepLink.absoluteString) {
                        bindings.openUrl(deepLink.absoluteString)
                    } else {
                        GGLog.info("tikTok", "a short link did not resolve to a post; opening it as it is")
                        bindings.openUrl(url.absoluteString)
                    }
                }
            })
            return true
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
    static let xSection = GGMenuSectionID("x.main")
    static let xMirrorsTab = GGMenuTabID("x.mirrors")
    static let tikTokMirrorsTab = GGMenuTabID("tikTok.mirrors")
    static let instagramMirrorsTab = GGMenuTabID("instagram.mirrors")

    private static func registerMirrors(source: GGPostSource, tab: GGMenuTabID, section: GGMenuSectionID, id: String, isVisible: @escaping (GGMenuContext) -> Bool) {
        let site: GGLinkMirrors.Site
        let siteName: String
        switch source {
        case .tikTok:
            site = .tikTok
            siteName = "TikTok"
        case .instagram:
            site = .instagram
            siteName = "Instagram"
        case .x:
            site = .x
            siteName = "X"
        }
        GGMenuRegistry.register(tab: GGMenuTabDescriptor(id: tab, parent: .tab(.mediaDownloads), title: { GGStrings.Mirrors.title }, makeScreen: { context in
            return ggMakeDomainListScreen(menuContext: context, setting: GGExtrasSettings.mirrors(for: site), defaults: site.defaultMirrors, normalize: { GGLinkMirrors.normalizedDomain($0, site: site) }, footer: { GGStrings.Mirrors.footer(site: siteName) })
        }, searchKeywords: { [GGStrings.Mirrors.keywords] }))
        GGMenuRegistry.register(GGMenuRow(id: id, section: section, order: 400, title: { GGStrings.Mirrors.rowTitle(site: siteName) }, subtitle: { GGStrings.Mirrors.info }, kind: .tab(tab), isVisible: isVisible, label: { _ in
            return "\(GGExtrasSettings.mirrors(for: site).value.count)"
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

        GGMenuRegistry.register(section: GGMenuSectionDescriptor(id: GGTikTokMenu.xSection, screen: .tab(.mediaDownloads), order: 370, header: { GGStrings.X.Menu.header }, footer: { _ in GGStrings.X.Menu.footer }))
        GGMenuRegistry.register(GGMenuRow(
            id: "x.isEnabled",
            section: GGTikTokMenu.xSection,
            order: 100,
            title: { GGStrings.X.Menu.enable },
            subtitle: { GGStrings.X.Menu.enableInfo },
            kind: .toggle(.global(GGXSettings.isEnabled)),
            searchKeywords: { [GGStrings.X.Menu.keywords] }
        ))
        let isXEnabled: (GGMenuContext) -> Bool = { _ in GGXSettings.isEnabled.value }
        GGMenuRegistry.register(GGMenuRow(
            id: "x.autoSend",
            section: GGTikTokMenu.xSection,
            order: 200,
            title: { GGStrings.TikTok.Menu.autoSend },
            subtitle: { GGStrings.TikTok.Menu.autoSendInfo },
            kind: .toggle(.global(GGXSettings.autoSend)),
            isVisible: isXEnabled
        ))
        GGMenuRegistry.register(GGMenuRow(
            id: "x.saveToPhotos",
            section: GGTikTokMenu.xSection,
            order: 300,
            title: { GGStrings.TikTok.Menu.saveToPhotos },
            subtitle: { GGStrings.TikTok.Menu.saveToPhotosInfo },
            kind: .toggle(.global(GGXSettings.saveToPhotos)),
            isVisible: isXEnabled
        ))
        GGTikTokMenu.registerMirrors(source: .x, tab: GGTikTokMenu.xMirrorsTab, section: GGTikTokMenu.xSection, id: "x.mirrors", isVisible: isXEnabled)
    }
}
