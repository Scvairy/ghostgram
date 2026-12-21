import Foundation

/// X's signed-out web API, as its own web app reads a post: a guest token (`api.x.com/1.1/guest/activate.json`),
/// then `TweetResultByRestId`. A post's videos and GIFs come as progressive MP4s on `video.twimg.com`, its
/// photos on `pbs.twimg.com`.
enum GGXPage {
    /// The web app's public bearer token (the same for every signed-out visitor).
    static let bearerToken = "AAAAAAAAAAAAAAAAAAAAANRILgAAAAAAnNwIzUejRCOuH5E6I8xnZz4puTs%3D1Zv7ttfk8LF81IUq16cHjhLTvJu4FA33AGWWjCpTnA"
    /// The persisted query (as of 2026-12; it changes now and then, and the job then fails with «could not read the page»).
    static let tweetQueryPath = "https://x.com/i/api/graphql/2ICDjqPd81tulZcYrtpTuQ/TweetResultByRestId"

    static func guestActivateURL() -> URL? {
        return URL(string: "https://api.x.com/1.1/guest/activate.json")
    }

    static func guestToken(fromJSON text: String) -> String? {
        guard let data = text.data(using: .utf8), let object = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any], let token = object["guest_token"] as? String, !token.isEmpty else {
            return nil
        }
        return token
    }

    static func tweetURL(id: String) -> URL? {
        let variables = "{\"tweetId\":\"\(id)\",\"withCommunity\":false,\"includePromotedContent\":false,\"withVoice\":false}"
        let enabled = ["creator_subscriptions_tweet_preview_api_enabled", "tweetypie_unmention_optimization_enabled", "responsive_web_edit_tweet_api_enabled", "graphql_is_translatable_rweb_tweet_is_translatable_enabled", "view_counts_everywhere_api_enabled", "longform_notetweets_consumption_enabled", "freedom_of_speech_not_reach_fetch_enabled", "standardized_nudges_misinfo", "tweet_with_visibility_results_prefer_gql_limited_actions_policy_enabled", "longform_notetweets_rich_text_read_enabled", "longform_notetweets_inline_media_enabled", "responsive_web_graphql_exclude_directive_enabled", "responsive_web_graphql_timeline_navigation_enabled"]
        let disabled = ["responsive_web_twitter_article_tweet_consumption_enabled", "tweet_awards_web_tipping_enabled", "verified_phone_label_enabled", "responsive_web_media_download_video_enabled", "responsive_web_graphql_skip_user_profile_image_extensions_enabled", "responsive_web_enhance_cards_enabled"]
        let features = "{" + (enabled.map { "\"\($0)\":true" } + disabled.map { "\"\($0)\":false" }).joined(separator: ",") + "}"
        var components = URLComponents(string: GGXPage.tweetQueryPath)
        components?.queryItems = [
            URLQueryItem(name: "variables", value: variables),
            URLQueryItem(name: "features", value: features),
            URLQueryItem(name: "fieldToggles", value: "{\"withArticleRichContentState\":false}")
        ]
        return components?.url
    }

    static func item(fromJSON text: String, id: String) -> Result<GGTikTokItem, GGTikTokError> {
        guard let data = text.data(using: .utf8), let root = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] else {
            return .failure(.parse)
        }
        guard let rootData = root["data"] as? [String: Any] else {
            return .failure(root["errors"] != nil ? .unavailable : .parse)
        }
        // A deleted, protected or age-restricted post: `TweetUnavailable`, `TweetTombstone`, or no result.
        guard let tweetResult = rootData["tweetResult"] as? [String: Any], var result = tweetResult["result"] as? [String: Any] else {
            return .failure(.unavailable)
        }
        if let inner = result["tweet"] as? [String: Any] {
            // `TweetWithVisibilityResults`
            result = inner
        }
        guard let legacy = result["legacy"] as? [String: Any] else {
            return .failure(.unavailable)
        }
        let userResult = ((result["core"] as? [String: Any])?["user_results"] as? [String: Any])?["result"] as? [String: Any]
        let author = ((userResult?["core"] as? [String: Any])?["screen_name"] as? String) ?? ((userResult?["legacy"] as? [String: Any])?["screen_name"] as? String)

        let media = ((legacy["extended_entities"] as? [String: Any])?["media"] as? [[String: Any]]) ?? []
        var entries: [GGTikTokPhoto] = []
        for item in media {
            if let entry = GGXPage.entry(item) {
                entries.append(entry)
            }
        }
        if entries.isEmpty {
            // A post without media: nothing to download.
            return .failure(.badLink)
        }
        if entries.count == 1, let entry = entries.first, entry.isVideo {
            return .success(GGTikTokItem(id: id, author: author, media: .video(urls: entry.urls, width: entry.width, height: entry.height, duration: entry.duration), source: .x))
        }
        return .success(GGTikTokItem(id: id, author: author, media: .photos(entries), source: .x))
    }

    /// A video or GIF: its MP4 variants, highest bitrate first (the HLS playlist is skipped). A photo: the
    /// original size.
    private static func entry(_ media: [String: Any]) -> GGTikTokPhoto? {
        let info = media["original_info"] as? [String: Any]
        let width = GGXPage.int(info?["width"]) ?? 0
        let height = GGXPage.int(info?["height"]) ?? 0
        let type = media["type"] as? String
        if type == "video" || type == "animated_gif" {
            guard let videoInfo = media["video_info"] as? [String: Any], let variants = videoInfo["variants"] as? [[String: Any]] else {
                return nil
            }
            let mp4 = variants.filter { ($0["content_type"] as? String) == "video/mp4" }.sorted(by: { (GGXPage.int($0["bitrate"]) ?? 0) > (GGXPage.int($1["bitrate"]) ?? 0) })
            let urls = mp4.compactMap { variant -> URL? in
                guard let string = variant["url"] as? String, let url = URL(string: string), url.scheme?.lowercased() == "https", GGTikTokLinks.isAllowedHost(url.host, source: .x) else {
                    return nil
                }
                return url
            }
            if urls.isEmpty {
                return nil
            }
            let duration = Double(GGXPage.int(videoInfo["duration_millis"]) ?? 0) / 1000.0
            return GGTikTokPhoto(urls: urls, width: width, height: height, isVideo: true, duration: duration)
        }
        if type == "photo", let string = media["media_url_https"] as? String, let url = URL(string: string), url.scheme?.lowercased() == "https", GGTikTokLinks.isAllowedHost(url.host, source: .x) {
            var urls: [URL] = []
            if var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                components.queryItems = [URLQueryItem(name: "name", value: "orig")]
                if let original = components.url {
                    urls.append(original)
                }
            }
            urls.append(url)
            return GGTikTokPhoto(urls: urls, width: width, height: height)
        }
        return nil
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
}
