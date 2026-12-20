import Foundation

/// Reading Instagram's signed-out web responses: the LSD token of its home page, and a post's GraphQL answer
/// (`data.xig_polaris_media.if_not_gated_logged_out`: a video, a photo or a carousel of both).
enum GGInstagramPage {
    /// The persisted query Instagram's own signed-out post page runs (as of 2026-12; it changes now and then,
    /// and the job then fails with «could not read the page»).
    static let postQueryDocId = "27130156389949648"

    private static let eqmcPattern: NSRegularExpression? = try? NSRegularExpression(pattern: "<script\\b[^>]*\\bid=\"__eqmc\"[^>]*>(.*?)</script>", options: [.dotMatchesLineSeparators])
    private static let lsdPattern: NSRegularExpression? = try? NSRegularExpression(pattern: "\\[\"LSD\",\\[\\],\\{\"token\":\"([^\"]+)\"", options: [])
    private static let durationPattern: NSRegularExpression? = try? NSRegularExpression(pattern: "mediaPresentationDuration=\"PT(?:([0-9.]+)H)?(?:([0-9.]+)M)?(?:([0-9.]+)S)?\"", options: [])

    static func lsdToken(fromHTML html: String) -> String? {
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        if let match = GGInstagramPage.eqmcPattern?.firstMatch(in: html, options: [], range: range), let jsonRange = Range(match.range(at: 1), in: html), let data = String(html[jsonRange]).data(using: .utf8), let object = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any], let token = object["l"] as? String, !token.isEmpty {
            return token
        }
        if let match = GGInstagramPage.lsdPattern?.firstMatch(in: html, options: [], range: range), let tokenRange = Range(match.range(at: 1), in: html) {
            return String(html[tokenRange])
        }
        return nil
    }

    static func item(fromJSON text: String, shortcode: String) -> Result<GGTikTokItem, GGTikTokError> {
        var json = Substring(text)
        // Facebook's anti-JSON-hijacking prefix, when it is there.
        if json.hasPrefix("for (;;);") {
            json = json.dropFirst("for (;;);".count)
        }
        guard let data = String(json).data(using: .utf8), let root = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] else {
            return .failure(.parse)
        }
        guard let rootData = root["data"] as? [String: Any] else {
            return .failure(root["errors"] != nil ? .unavailable : .parse)
        }
        // A private, deleted or age-gated post: no media for a signed-out client.
        guard let container = rootData["xig_polaris_media"] as? [String: Any], let media = container["if_not_gated_logged_out"] as? [String: Any] else {
            return .failure(.unavailable)
        }
        let author = (media["user"] as? [String: Any])?["username"] as? String

        if let carousel = media["carousel_media"] as? [[String: Any]], !carousel.isEmpty {
            var entries: [GGTikTokPhoto] = []
            for child in carousel {
                if let entry = GGInstagramPage.entry(child) {
                    entries.append(entry)
                }
            }
            if entries.isEmpty {
                return .failure(.unavailable)
            }
            return .success(GGTikTokItem(id: shortcode, author: author, media: .photos(entries), source: .instagram))
        }
        guard let entry = GGInstagramPage.entry(media) else {
            return .failure(.unavailable)
        }
        if entry.isVideo {
            return .success(GGTikTokItem(id: shortcode, author: author, media: .video(urls: entry.urls, width: entry.width, height: entry.height, duration: entry.duration), source: .instagram))
        }
        return .success(GGTikTokItem(id: shortcode, author: author, media: .photos([entry]), source: .instagram))
    }

    /// One media of a post: the video's progressive MP4s (`video_versions`, best first, as Instagram lists
    /// them), or the photo's sizes (`image_versions2.candidates`, largest first).
    private static func entry(_ media: [String: Any]) -> GGTikTokPhoto? {
        let width = GGInstagramPage.int(media["original_width"]) ?? 0
        let height = GGInstagramPage.int(media["original_height"]) ?? 0
        let videoURLs = GGInstagramPage.urls(media["video_versions"])
        if !videoURLs.isEmpty {
            var duration = GGInstagramPage.double(media["video_duration"]) ?? 0.0
            if duration <= 0.0, let manifest = media["video_dash_manifest"] as? String {
                duration = GGInstagramPage.manifestDuration(manifest) ?? 0.0
            }
            return GGTikTokPhoto(urls: videoURLs, width: width, height: height, isVideo: true, duration: duration)
        }
        if GGInstagramPage.int(media["media_type"]) == 2 {
            // A video without a progressive file (DASH only): not something to save or send.
            return nil
        }
        let imageURLs = GGInstagramPage.urls((media["image_versions2"] as? [String: Any])?["candidates"])
        if imageURLs.isEmpty {
            return nil
        }
        return GGTikTokPhoto(urls: imageURLs, width: width, height: height)
    }

    static func manifestDuration(_ manifest: String) -> Double? {
        let range = NSRange(manifest.startIndex..<manifest.endIndex, in: manifest)
        guard let match = GGInstagramPage.durationPattern?.firstMatch(in: manifest, options: [], range: range) else {
            return nil
        }
        var seconds = 0.0
        for (index, multiplier) in [(1, 3600.0), (2, 60.0), (3, 1.0)] {
            if let groupRange = Range(match.range(at: index), in: manifest), let value = Double(manifest[groupRange]) {
                seconds += value * multiplier
            }
        }
        return seconds > 0.0 ? seconds : nil
    }

    /// `[{url: …}, …]` → the https addresses on Instagram's own hosts, in order, without repeats.
    private static func urls(_ value: Any?) -> [URL] {
        guard let list = value as? [[String: Any]] else {
            return []
        }
        var result: [URL] = []
        for item in list {
            guard let string = item["url"] as? String, let url = URL(string: string), url.scheme?.lowercased() == "https", GGTikTokLinks.isAllowedHost(url.host, source: .instagram) else {
                continue
            }
            if !result.contains(url) {
                result.append(url)
            }
        }
        return result
    }

    private static func int(_ value: Any?) -> Int? {
        if let number = value as? NSNumber {
            return number.intValue
        }
        if let string = value as? String {
            return Int(string)
        }
        return nil
    }

    private static func double(_ value: Any?) -> Double? {
        if let number = value as? NSNumber {
            return number.doubleValue
        }
        if let string = value as? String {
            return Double(string)
        }
        return nil
    }
}
