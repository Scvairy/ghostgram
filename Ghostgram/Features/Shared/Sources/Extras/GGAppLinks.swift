import Foundation

/// Converts supported web destinations only at open time, leaving shared and copied URLs intact.
public enum GGAppLinks {
    /// TikTok's app scheme (the international app), as `LSApplicationQueriesSchemes` lists it.
    public static let tikTokScheme = "snssdk1233"

    /// `url` (after `GGLinkMirrors.resolve`) as a link into the app it belongs to, or nil.
    public static func deepLink(for url: URL, youtube: Bool, twitter: Bool, instagram: Bool = false, tikTok: Bool = false) -> URL? {
        guard youtube || twitter || instagram || tikTok, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
              parts.user == nil, parts.password == nil, parts.port == nil,
              let host = parts.host?.lowercased() else {
            return nil
        }
        let path = parts.percentEncodedPath.split(separator: "/")
        switch host {
        case "youtu.be", "www.youtu.be":
            guard youtube, path.count == 1, isIdentifier(path[0]) else { return nil }
            parts.scheme = "youtube"
            parts.host = "www.youtube.com"
            parts.path = "/watch"
            let query = parts.percentEncodedQuery?.split(separator: "&").filter {
                $0.split(separator: "=", maxSplits: 1).first?.removingPercentEncoding != "v"
            } ?? []
            parts.percentEncodedQuery = (["v=\(path[0])"] + query.map(String.init)).joined(separator: "&")
            return parts.url
        case "youtube.com", "www.youtube.com", "m.youtube.com":
            guard youtube else { return nil }
            parts.scheme = "youtube"
            parts.host = "www.youtube.com"
            return parts.url
        case "x.com", "www.x.com", "mobile.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com":
            guard twitter else { return nil }
            if path.count >= 3, path[1] == "status", isIdentifier(path[0], dash: false) {
                return status(path[2])
            }
            if path.count == 4, path[0] == "i", path[1] == "web", path[2] == "status" {
                return status(path[3])
            }
            guard path.count == 1, path[0].count <= 15, isIdentifier(path[0], dash: false),
                  !reservedPaths.contains(path[0].lowercased()) else { return nil }
            return URL(string: "twitter://user?screen_name=\(path[0])")
        case "instagram.com", "www.instagram.com", "m.instagram.com", "instagr.am", "www.instagr.am":
            guard instagram else { return nil }
            // `/reel/<code>`, `/p/<code>`, `/tv/<code>`, also under a username.
            let postKinds: Set<String> = ["p", "reel", "reels", "tv"]
            var codeIndex: Int?
            if path.count >= 2, postKinds.contains(String(path[0])) {
                codeIndex = 1
            } else if path.count >= 3, postKinds.contains(String(path[1])), isIdentifier(path[0], dash: false, dot: true) {
                codeIndex = 2
            }
            if let codeIndex {
                guard isIdentifier(path[codeIndex]), let mediaId = GGLinkMirrors.instagramMediaId(shortcode: String(path[codeIndex])) else { return nil }
                return URL(string: "instagram://media?id=\(mediaId)")
            }
            guard path.count == 1, path[0].count <= 30, isIdentifier(path[0], dash: false, dot: true),
                  !instagramReservedPaths.contains(path[0].lowercased()) else { return nil }
            return URL(string: "instagram://user?username=\(path[0])")
        case "tiktok.com", "www.tiktok.com", "m.tiktok.com":
            guard tikTok else { return nil }
            // `/@user/video/<id>`, `/@user/photo/<id>`, `/v/<id>.html`.
            if path.count >= 3, path[0].hasPrefix("@"), path[1] == "video" || path[1] == "photo" {
                return tikTokItem(path[2])
            }
            if path.count == 2, path[0] == "v", path[1].hasSuffix(".html") {
                return tikTokItem(path[1].dropLast(5))
            }
            return nil
        default:
            return nil
        }
    }

    /// A short link whose post is known only after its redirect (`vm.tiktok.com/…`, `tiktok.com/t/…`,
    /// `instagram.com/share/…`): the site's own host, after `GGLinkMirrors.resolve`.
    public static func isShortLink(_ url: URL, instagram: Bool, tikTok: Bool) -> Bool {
        guard url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http", let host = url.host?.lowercased() else {
            return false
        }
        let path = url.path.split(separator: "/")
        if tikTok {
            if (host == "vm.tiktok.com" || host == "vt.tiktok.com") && path.count == 1 {
                return true
            }
            if (host == "tiktok.com" || host == "www.tiktok.com" || host == "m.tiktok.com") && path.count == 2 && path[0] == "t" {
                return true
            }
        }
        if instagram, host == "instagram.com" || host == "www.instagram.com", path.count >= 2, path[0] == "share" {
            return true
        }
        return false
    }

    private static let instagramReservedPaths: Set<String> = [
        "about", "accounts", "challenge", "developer", "direct", "explore", "legal", "p", "reel", "reels",
        "share", "stories", "tv", "web"
    ]

    private static func tikTokItem(_ id: Substring) -> URL? {
        guard id.count >= 6, id.count <= 25, id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return URL(string: "\(tikTokScheme)://aweme/detail/\(id)")
    }

    private static let reservedPaths: Set<String> = [
        "about", "account", "compose", "download", "explore", "hashtag", "help", "home", "i",
        "intent", "jobs", "login", "logout", "messages", "notifications", "privacy", "search",
        "settings", "share", "signup", "tos"
    ]

    private static func status(_ id: Substring) -> URL? {
        guard id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return URL(string: "twitter://status?id=\(id)")
    }

    private static func isIdentifier(_ value: Substring, dash: Bool = true, dot: Bool = false) -> Bool {
        return !value.isEmpty && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || (dash && $0 == "-") || (dot && $0 == ".")) }
    }
}
