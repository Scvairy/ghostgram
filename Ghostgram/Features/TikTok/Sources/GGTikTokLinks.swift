import Foundation

/// The site a post comes from. The module started with TikTok; Instagram Reels and posts take the same
/// path (owner 2026-12-20: «то же самое, что для TikTok, но для Instagram Reels»), each with its own switch.
enum GGPostSource: Equatable, Hashable {
    case tikTok
    case instagram
}

/// A TikTok or Instagram link as it was found in text.
enum GGTikTokLink: Equatable {
    /// The post's id is in the link itself (`/@user/video/<id>`, `/@user/photo/<id>`, `m.tiktok.com/v/<id>.html`).
    case item(id: String)
    /// A short link (`vm.` / `vt.tiktok.com/…`, `tiktok.com/t/…`): the id is known after its redirect.
    case short(URL)
    /// An Instagram post by its shortcode (`/reel/<code>`, `/reels/<code>`, `/p/<code>`, `/tv/<code>`).
    case instagram(shortcode: String)
    /// An Instagram share link (`instagram.com/share/reel/<token>`): the shortcode is known after its redirect.
    case instagramShare(URL)

    var source: GGPostSource {
        switch self {
        case .item, .short:
            return .tikTok
        case .instagram, .instagramShare:
            return .instagram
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
        }
    }
}

enum GGTikTokLinks {
    /// Any `host/path` in text; which site it is (the site itself or one of its mirrors) is decided by its host.
    private static let finder: NSRegularExpression? = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9_./@-])(?:https?://)?(?:[a-z0-9-]+\\.)+[a-z]{2,}/[^\\s<>\"'«»]+", options: [.caseInsensitive])

    /// The user's list of mirror domains for a site (owner 2026-12-21: kkinstagram.com, tnktok.com): sites
    /// people share instead of the original for a better Telegram preview. A mirror's link is read as the
    /// original's (`kkinstagram.com/reel/X` → `www.instagram.com/reel/X`); nothing is ever requested from it.
    /// Set by the module from its settings; main thread.
    static var mirrorDomains: (GGPostSource) -> [String] = { _ in [] }

    /// Embed-fix mirrors known on 2026-12-21: the lists' defaults.
    static let defaultTikTokMirrors: [String] = ["tnktok.com", "vxtiktok.com", "tfxktok.com", "tiktxk.com", "tiktokez.com"]
    static let defaultInstagramMirrors: [String] = ["kkinstagram.com", "ddinstagram.com", "vxinstagram.com", "uuinstagram.com", "instagramez.com", "eeinstagram.com"]

    /// The site's own domain a mirror stands for.
    private static func canonicalDomain(_ source: GGPostSource) -> String {
        switch source {
        case .tikTok:
            return "tiktok.com"
        case .instagram:
            return "instagram.com"
        }
    }

    /// What a user typed into a mirror list, as a bare domain: no scheme, path, port or `www.`; nil when it
    /// is not a domain or is the site itself.
    static func normalizedMirrorDomain(_ input: String, source: GGPostSource) -> String? {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let schemeRange = value.range(of: "://") {
            value = String(value[schemeRange.upperBound...])
        }
        if let end = value.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" || $0 == ":" }) {
            value = String(value[..<end])
        }
        while value.hasPrefix("www.") {
            value.removeFirst(4)
        }
        while value.hasSuffix(".") {
            value.removeLast()
        }
        let labels = value.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ label in
            return !label.isEmpty && label.count <= 63 && label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
        }) else {
            return nil
        }
        if GGTikTokLinks.isOwnDomain(value, source: source) {
            return nil
        }
        return value
    }

    private static func isOwnDomain(_ host: String, source: GGPostSource) -> Bool {
        switch source {
        case .tikTok:
            return host == "tiktok.com" || host.hasSuffix(".tiktok.com")
        case .instagram:
            return host == "instagram.com" || host.hasSuffix(".instagram.com") || host == "instagr.am" || host == "www.instagr.am"
        }
    }

    /// `url` with a mirror's host replaced by the site's (`vm.tnktok.com` → `vm.tiktok.com`), or as it is.
    static func resolvingMirror(_ url: URL) -> URL {
        guard let host = url.host?.lowercased() else {
            return url
        }
        for source in [GGPostSource.tikTok, GGPostSource.instagram] {
            if GGTikTokLinks.isOwnDomain(host, source: source) {
                return url
            }
            for mirror in GGTikTokLinks.mirrorDomains(source) {
                let mirror = mirror.lowercased()
                guard !mirror.isEmpty, host == mirror || host.hasSuffix("." + mirror) else {
                    continue
                }
                let prefix = String(host.dropLast(mirror.count))
                // `kkinstagram.com` → `www.instagram.com`; a subdomain carries over (`vm.tnktok.com`).
                let canonical = prefix.isEmpty ? "www." + GGTikTokLinks.canonicalDomain(source) : prefix + GGTikTokLinks.canonicalDomain(source)
                guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                    return url
                }
                components.host = canonical
                components.scheme = "https"
                components.port = nil
                return components.url ?? url
            }
        }
        return url
    }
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
    static func links(in text: String, sources: Set<GGPostSource> = [.tikTok, .instagram]) -> [GGTikTokLink] {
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
    static func removingLinks(from text: String, sources: Set<GGPostSource> = [.tikTok, .instagram]) -> String {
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

    /// Instagram's numeric media id from a shortcode (base64 digits, most significant first). Private posts
    /// carry 28 more characters after the shortcode proper.
    static func instagramMediaId(shortcode: String) -> String? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        var code = Substring(shortcode)
        if code.count > 28 {
            code = code.dropLast(28)
        }
        var value: UInt64 = 0
        for character in code {
            guard let digit = alphabet.firstIndex(of: character) else {
                return nil
            }
            let (shifted, overflow) = value.multipliedReportingOverflow(by: 64)
            if overflow {
                return nil
            }
            value = shifted + UInt64(digit)
        }
        return value == 0 ? nil : String(value)
    }
}
