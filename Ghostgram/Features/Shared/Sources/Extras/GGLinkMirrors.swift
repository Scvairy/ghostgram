import Foundation

/// Embed-fix mirrors: sites people share instead of the original for a better Telegram preview
/// (kkinstagram.com, tnktok.com, fxtwitter.com…). A mirror's link stands for the original's: the TikTok and
/// Instagram downloads and «Open in …» read it as the site's own link (owner 2026-12-21). Nothing here ever
/// talks to a mirror. Foundation only (host-tested); the user's lists are settings of `GGExtrasSettings`.
public enum GGLinkMirrors {
    public enum Site: CaseIterable {
        case tikTok
        case instagram
        case x

        /// The site's own domain a mirror stands for.
        public var canonicalDomain: String {
            switch self {
            case .tikTok:
                return "tiktok.com"
            case .instagram:
                return "instagram.com"
            case .x:
                return "x.com"
            }
        }

        /// What a list starts with (known on 2026-12-21).
        public var defaultMirrors: [String] {
            switch self {
            case .tikTok:
                return ["tnktok.com", "vxtiktok.com", "tfxktok.com", "tiktxk.com", "tiktokez.com"]
            case .instagram:
                return ["kkinstagram.com", "ddinstagram.com", "vxinstagram.com", "uuinstagram.com", "instagramez.com", "eeinstagram.com"]
            case .x:
                return ["fxtwitter.com", "fixupx.com", "vxtwitter.com", "fixvx.com", "twittpr.com", "hitlerx.com"]
            }
        }

        /// The site itself (never a mirror of itself).
        public func isOwnHost(_ host: String) -> Bool {
            let isDomain: (String) -> Bool = { domain in
                return host == domain || host.hasSuffix("." + domain)
            }
            switch self {
            case .tikTok:
                return isDomain("tiktok.com")
            case .instagram:
                return isDomain("instagram.com") || isDomain("instagr.am")
            case .x:
                return isDomain("x.com") || isDomain("twitter.com")
            }
        }
    }

    /// The site of a mirror host, and the site's host it maps to (`vm.tnktok.com` → `vm.tiktok.com`; the bare
    /// mirror → `www.<site>`, or `x.com`). nil for any other host.
    public static func canonicalHost(_ host: String, mirrors: (Site) -> [String]) -> (site: Site, host: String)? {
        let host = host.lowercased()
        for site in Site.allCases {
            if site.isOwnHost(host) {
                return nil
            }
        }
        for site in Site.allCases {
            for mirror in mirrors(site) {
                let mirror = mirror.lowercased()
                guard !mirror.isEmpty, host == mirror || host.hasSuffix("." + mirror) else {
                    continue
                }
                let prefix = String(host.dropLast(mirror.count))
                switch site {
                case .tikTok:
                    // TikTok's short-link hosts carry over (`vm.tnktok.com` → `vm.tiktok.com`).
                    let known: Set<String> = ["vm.", "vt.", "m."]
                    return (site, known.contains(prefix) ? prefix + site.canonicalDomain : "www." + site.canonicalDomain)
                case .instagram:
                    // `d.ddinstagram.com` (direct media) and the like are the mirror's own.
                    return (site, "www." + site.canonicalDomain)
                case .x:
                    // fxtwitter's `d.` / `m.` and similar subdomains are its own, not X's.
                    return (site, site.canonicalDomain)
                }
            }
        }
        return nil
    }

    /// `url` on the site itself when its host is one of the mirrors, else `url` unchanged.
    public static func resolve(_ url: URL, mirrors: (Site) -> [String]) -> URL {
        guard let host = url.host, let mapped = GGLinkMirrors.canonicalHost(host, mirrors: mirrors), var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        components.scheme = "https"
        components.host = mapped.host
        components.port = nil
        components.user = nil
        components.password = nil
        return components.url ?? url
    }

    /// What a user typed into a mirror list, as a bare domain: no scheme, path, port or `www.`; nil when it is
    /// not a domain or is the site itself.
    public static func normalizedDomain(_ input: String, site: Site) -> String? {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let schemeRange = value.range(of: "://") {
            value = String(value[schemeRange.upperBound...])
        }
        if let at = value.firstIndex(of: "@"), value[..<at].allSatisfy({ $0 != "/" }) {
            value = String(value[value.index(after: at)...])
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
        if Site.allCases.contains(where: { $0.isOwnHost(value) }) {
            return nil
        }
        return value
    }

    /// Instagram's numeric media id from a shortcode (base64 digits, most significant first). Private posts
    /// carry 28 more characters after the shortcode proper.
    public static func instagramMediaId(shortcode: String) -> String? {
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
