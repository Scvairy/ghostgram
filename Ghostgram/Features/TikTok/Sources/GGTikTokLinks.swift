import Foundation
import GGFeaturesShared

/// The site a post comes from. The module started with TikTok; Instagram Reels and posts take the same
/// path (owner 2026-12-20: «то же самое, что для TikTok, но для Instagram Reels»), each with its own switch.
enum GGPostSource: Equatable, Hashable {
    case tikTok
    case instagram
    /// X (Twitter) posts with videos or photos (owner 2026-12-21: «make x/twitter videos downloader»).
    case x

    static let all: [GGPostSource] = [.tikTok, .instagram, .x]
}

/// A TikTok, Instagram or X link as it was found in text.
enum GGTikTokLink: Equatable {
    /// The post's id is in the link itself (`/@user/video/<id>`, `/@user/photo/<id>`, `m.tiktok.com/v/<id>.html`).
    case item(id: String)
    /// A short link (`vm.` / `vt.tiktok.com/…`, `tiktok.com/t/…`): the id is known after its redirect.
    case short(URL)
    /// An Instagram post by its shortcode (`/reel/<code>`, `/reels/<code>`, `/p/<code>`, `/tv/<code>`).
    case instagram(shortcode: String)
    /// An Instagram share link (`instagram.com/share/reel/<token>`): the shortcode is known after its redirect.
    case instagramShare(URL)
    /// An X post by its id (`x.com/<user>/status/<id>`, `twitter.com/…`, `/i/web/status/<id>`).
    case tweet(id: String)

    var source: GGPostSource {
        switch self {
        case .item, .short:
            return .tikTok
        case .instagram, .instagramShare:
            return .instagram
        case .tweet:
            return .x
        }
    }

    /// The key a job is known by (one job per post).
    var key: String {
        switch self {
        case let .item(id):
            return "item:" + id
        case let .short(url):
            return "short:" + url.absoluteString
        case let .instagram(shortcode):
            return "instagram:" + shortcode
        case let .instagramShare(url):
            return "instagramShare:" + url.absoluteString
        case let .tweet(id):
            return "tweet:" + id
        }
    }
}

enum GGTikTokLinks {
    /// Any `host/path` in text; which site it is (the site itself or one of its mirrors) is decided by its host.
    private static let finder: NSRegularExpression? = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9_./@-])(?:https?://)?(?:[a-z0-9-]+\\.)+[a-z]{2,}/[^\\s<>\"'«»]+", options: [.caseInsensitive])

    /// The user's mirror domains of a site (owner 2026-12-21: kkinstagram.com, tnktok.com): a mirror's link is
    /// read as the original's (`kkinstagram.com/reel/X` → `www.instagram.com/reel/X`, `GGLinkMirrors`);
    /// nothing is ever requested from it. Set by the module from `GGExtrasSettings`; main thread.
    static var mirrorDomains: (GGPostSource) -> [String] = { _ in [] }

    /// `url` with a mirror's host replaced by the site's (`vm.tnktok.com` → `vm.tiktok.com`), or as it is.
    static func resolvingMirror(_ url: URL) -> URL {
        return GGLinkMirrors.resolve(url, mirrors: { site in
            switch site {
            case .tikTok:
                return GGTikTokLinks.mirrorDomains(.tikTok)
            case .instagram:
                return GGTikTokLinks.mirrorDomains(.instagram)
            case .x:
                return GGTikTokLinks.mirrorDomains(.x)
            }
        })
    }

    /// `/<user>/status/<id>` (also `/statuses/`, `/i/web/status/<id>`, with `/video/1` or `/photo/1` after it).
    private static let tweetPattern: NSRegularExpression? = try? NSRegularExpression(pattern: "^/(?:[A-Za-z0-9_]{1,15}|i/web)/status(?:es)?/([0-9]{1,25})(?:[/?#]|$)", options: [.caseInsensitive])
    private static let itemIdPattern: NSRegularExpression? = try? NSRegularExpression(pattern: "/(?:video|photo|v)/([0-9]{6,25})(?:\\.html)?(?:[/?#]|$)", options: [.caseInsensitive])
    /// `/reel/<code>`, also under a username (`/<user>/reel/<code>`). Shortcodes are case-sensitive.
    private static let shortcodePattern: NSRegularExpression? = try? NSRegularExpression(pattern: "^/(?:[A-Za-z0-9._]{1,30}/)?(?:p|reel|reels|tv)/([A-Za-z0-9_-]{5,60})(?:/|$)", options: [])
    private static let sharePattern: NSRegularExpression? = try? NSRegularExpression(pattern: "^/share/(?:(?:p|reel|reels|tv)/)?[A-Za-z0-9_-]{4,}/?$", options: [])

    /// The words a text must contain before the regular expression runs: the site's name and its mirrors.
    private static func marker(for source: GGPostSource) -> [String] {
        var result: [String]
        switch source {
        case .tikTok:
            result = ["tiktok"]
        case .instagram:
            result = ["instagram", "instagr.am"]
        case .x:
            result = ["x.com", "twitter.com"]
        }
        result.append(contentsOf: GGTikTokLinks.mirrorDomains(source))
        return result
    }

    static func mayContainLinks(_ text: String, sources: Set<GGPostSource>) -> Bool {
        for source in sources {
            for marker in GGTikTokLinks.marker(for: source) where text.range(of: marker, options: .caseInsensitive) != nil {
                return true
            }
        }
        return false
    }

    /// Hosts a job for `source` may talk to: the site and its media CDNs. Everything else (a redirect to a
    /// third party included) is refused.
    static func isAllowedHost(_ host: String?, source: GGPostSource) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else {
            return false
        }
        let isDomain: (String) -> Bool = { domain in
            return host == domain || host.hasSuffix("." + domain)
        }
        switch source {
        case .tikTok:
            if isDomain("tiktok.com") || isDomain("tiktokcdn.com") || isDomain("tiktokv.com") {
                return true
            }
            // Regional CDNs: tiktokcdn-eu.com, tiktokcdn-us.com…
            let labels = host.split(separator: ".")
            if labels.count >= 2 {
                let domain = labels[labels.count - 2]
                if domain.hasPrefix("tiktokcdn") && labels[labels.count - 1] == "com" {
                    return true
                }
            }
            return false
        case .instagram:
            // The site, and the CDNs its media come from (`scontent-*.cdninstagram.com`, `*.fna.fbcdn.net`).
            return isDomain("instagram.com") || isDomain("instagr.am") || isDomain("cdninstagram.com") || isDomain("fbcdn.net")
        case .x:
            // The site and its API (`api.x.com`), and its media (`video.twimg.com`, `pbs.twimg.com`).
            return isDomain("x.com") || isDomain("twitter.com") || isDomain("twimg.com")
        }
    }

    /// The post id in a full TikTok link, if it has one.
    static func itemId(in url: URL) -> String? {
        return GGTikTokLinks.firstGroup(GGTikTokLinks.itemIdPattern, in: url.path)
    }

    /// The shortcode in a full Instagram link, if it has one; also in a login page's `next` (where a share
    /// link may lead a signed-out client).
    static func instagramShortcode(in url: URL) -> String? {
        if let code = GGTikTokLinks.firstGroup(GGTikTokLinks.shortcodePattern, in: url.path) {
            return code
        }
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false), let next = components.queryItems?.first(where: { $0.name == "next" })?.value {
            let path = next.hasPrefix("/") ? next : (URL(string: next)?.path ?? "")
            return GGTikTokLinks.firstGroup(GGTikTokLinks.shortcodePattern, in: path.components(separatedBy: "?")[0])
        }
        return nil
    }

    private static func firstGroup(_ pattern: NSRegularExpression?, in string: String) -> String? {
        guard let pattern else {
            return nil
        }
        let range = NSRange(string.startIndex..<string.endIndex, in: string)
        guard let match = pattern.firstMatch(in: string, options: [], range: range), match.numberOfRanges > 1, let groupRange = Range(match.range(at: 1), in: string) else {
            return nil
        }
        return String(string[groupRange])
    }

    static func link(from url: URL) -> GGTikTokLink? {
        let url = GGTikTokLinks.resolvingMirror(url)
        guard let host = url.host?.lowercased() else {
            return nil
        }
        if host == "tiktok.com" || host.hasSuffix(".tiktok.com") {
            if let id = GGTikTokLinks.itemId(in: url) {
                return .item(id: id)
            }
            if host == "vm.tiktok.com" || host == "vt.tiktok.com" {
                if url.path.count > 1 {
                    return .short(url)
                }
                return nil
            }
            if url.path.lowercased().hasPrefix("/t/") && url.path.count > 3 {
                return .short(url)
            }
            return nil
        }
        if host == "instagram.com" || host.hasSuffix(".instagram.com") || host == "instagr.am" || host == "www.instagr.am" {
            // A share link first: `/share/reel/<token>` would otherwise read as user «share»'s Reel.
            if let sharePattern = GGTikTokLinks.sharePattern, sharePattern.firstMatch(in: url.path, options: [], range: NSRange(url.path.startIndex..<url.path.endIndex, in: url.path)) != nil {
                return GGTikTokLinks.https(url).map { .instagramShare($0) }
            }
            if let code = GGTikTokLinks.firstGroup(GGTikTokLinks.shortcodePattern, in: url.path) {
                return .instagram(shortcode: code)
            }
            return nil
        }
        if host == "x.com" || host == "www.x.com" || host == "mobile.x.com" || host == "twitter.com" || host == "www.twitter.com" || host == "mobile.twitter.com" {
            if let id = GGTikTokLinks.firstGroup(GGTikTokLinks.tweetPattern, in: url.path) {
                return .tweet(id: id)
            }
            return nil
        }
        return nil
    }

    private static func https(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.scheme = "https"
        return components.url
    }

    static func link(fromString string: String) -> GGTikTokLink? {
        var value = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.lowercased().hasPrefix("http://") && !value.lowercased().hasPrefix("https://") {
            value = "https://" + value
        }
        guard let url = URL(string: value) else {
            return nil
        }
        return GGTikTokLinks.link(from: url)
    }

    /// The links of `sources` in a text: each match's range and the post it leads to.
    private static func matches(in text: String, sources: Set<GGPostSource>) -> [(range: Range<String.Index>, link: GGTikTokLink)] {
        var result: [(range: Range<String.Index>, link: GGTikTokLink)] = []
        guard let finder = GGTikTokLinks.finder else {
            return []
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in finder.matches(in: text, options: [], range: range) {
            guard let matchRange = Range(match.range, in: text) else {
                continue
            }
            var candidate = String(text[matchRange])
            var end = matchRange.upperBound
            while let last = candidate.last, ".,;:!?)]}".contains(last) {
                candidate.removeLast()
                end = text.index(before: end)
            }
            if let link = GGTikTokLinks.link(fromString: candidate), sources.contains(link.source) {
                result.append((matchRange.lowerBound ..< end, link))
            }
        }
        return result
    }

    /// Every post of `sources` linked in a text, in order, without repeats.
    static func links(in text: String, sources: Set<GGPostSource> = Set(GGPostSource.all)) -> [GGTikTokLink] {
        guard GGTikTokLinks.mayContainLinks(text, sources: sources) else {
            return []
        }
        var result: [GGTikTokLink] = []
        for match in GGTikTokLinks.matches(in: text, sources: sources) where !result.contains(match.link) {
            result.append(match.link)
        }
        return result
    }

    /// `text` without its post links of `sources`: the caption of the video sent in the message's place.
    /// Other links (a profile, another site) stay. Spaces left around a link collapse; nothing but the
    /// links → "".
    static func removingLinks(from text: String, sources: Set<GGPostSource> = Set(GGPostSource.all)) -> String {
        var result = text
        for match in GGTikTokLinks.matches(in: text, sources: sources).reversed() {
            result.replaceSubrange(match.range, with: " ")
        }
        while result.contains("  ") {
            result = result.replacingOccurrences(of: "  ", with: " ")
        }
        let lines = result.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The page that carries a TikTok post's data, whatever form the link had (a photo post's own page does
    /// not have it; the same id under `/video/` does).
    static func pageURL(itemId: String) -> URL? {
        return URL(string: "https://www.tiktok.com/@_/video/" + itemId)
    }

    static func instagramMediaId(shortcode: String) -> String? {
        return GGLinkMirrors.instagramMediaId(shortcode: shortcode)
    }
}
