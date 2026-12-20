import Foundation

/// Converts supported web destinations only at open time, leaving shared and copied URLs intact.
public enum GGAppLinks {
    public static func deepLink(for url: URL, youtube: Bool, twitter: Bool) -> URL? {
        guard youtube || twitter, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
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
        default:
            return nil
        }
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

    private static func isIdentifier(_ value: Substring, dash: Bool = true) -> Bool {
        return value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || (dash && $0 == "-")) }
    }
}
