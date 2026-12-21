import Foundation
import XCTest

final class GGAppLinksTests: XCTestCase {
    private func link(_ value: String, youtube: Bool = true, twitter: Bool = true) -> String? {
        return GGAppLinks.deepLink(for: URL(string: value)!, youtube: youtube, twitter: twitter)?.absoluteString
    }

    func testYouTube() {
        XCTAssertEqual(link("https://youtu.be/Ab-C_d?t=12&list=A%2BB&v=other#foo"),
                       "youtube://www.youtube.com/watch?v=Ab-C_d&t=12&list=A%2BB#foo")
        XCTAssertEqual(link("https://m.youtube.com/shorts/A_bc"), "youtube://www.youtube.com/shorts/A_bc")
        XCTAssertEqual(link("https://www.youtube.com/watch?v=abc&t=2"), "youtube://www.youtube.com/watch?v=abc&t=2")
        XCTAssertNil(link("https://youtu.be/abc", youtube: false))
    }

    func testTwitter() {
        XCTAssertEqual(link("https://X.com/name/status/1839847348263263210?s=46"), "twitter://status?id=1839847348263263210")
        XCTAssertEqual(link("http://mobile.twitter.com/user/status/123/photo/1"), "twitter://status?id=123")
        XCTAssertEqual(link("https://x.com/i/web/status/123"), "twitter://status?id=123")
        XCTAssertEqual(link("https://twitter.com/Some_One/"), "twitter://user?screen_name=Some_One")
        XCTAssertNil(link("https://x.com/user/status/123", twitter: false))
    }

    private func app(_ value: String) -> String? {
        return GGAppLinks.deepLink(for: URL(string: value)!, youtube: false, twitter: false, instagram: true, tikTok: true)?.absoluteString
    }

    func testInstagram() {
        XCTAssertEqual(app("https://www.instagram.com/reel/Chunk8-jurw/?igsh=abc"), "instagram://media?id=2913440072144448240")
        XCTAssertEqual(app("https://instagram.com/p/Chunk8-jurw"), "instagram://media?id=2913440072144448240")
        XCTAssertEqual(app("https://www.instagram.com/some.user/reel/Chunk8-jurw/"), "instagram://media?id=2913440072144448240")
        XCTAssertEqual(app("https://www.instagram.com/some.user_1/"), "instagram://user?username=some.user_1")
        XCTAssertNil(app("https://www.instagram.com/explore/"))
        XCTAssertNil(app("https://www.instagram.com/stories/user/123/"))
        XCTAssertNil(link("https://www.instagram.com/reel/Chunk8-jurw/"))
    }

    func testTikTok() {
        XCTAssertEqual(app("https://www.tiktok.com/@some.one/video/7300000000000000001?is_from_webapp=1"), "snssdk1233://aweme/detail/7300000000000000001")
        XCTAssertEqual(app("https://m.tiktok.com/v/7300000000000000001.html"), "snssdk1233://aweme/detail/7300000000000000001")
        XCTAssertNil(app("https://www.tiktok.com/@some.one"))
        XCTAssertNil(app("https://vm.tiktok.com/ZMabc/"))
        XCTAssertTrue(GGAppLinks.isShortLink(URL(string: "https://vm.tiktok.com/ZMabc/")!, instagram: false, tikTok: true))
        XCTAssertTrue(GGAppLinks.isShortLink(URL(string: "https://www.tiktok.com/t/ZTabc/")!, instagram: false, tikTok: true))
        XCTAssertTrue(GGAppLinks.isShortLink(URL(string: "https://www.instagram.com/share/reel/BAabc/")!, instagram: true, tikTok: false))
        XCTAssertFalse(GGAppLinks.isShortLink(URL(string: "https://vm.tiktok.com/ZMabc/")!, instagram: true, tikTok: false))
    }

    func testMirrors() {
        let mirrors: (GGLinkMirrors.Site) -> [String] = { $0.defaultMirrors }
        func resolved(_ value: String) -> String {
            return GGLinkMirrors.resolve(URL(string: value)!, mirrors: mirrors).absoluteString
        }
        XCTAssertEqual(resolved("https://kkinstagram.com/reel/Chunk8-jurw/?igsh=1"), "https://www.instagram.com/reel/Chunk8-jurw/?igsh=1")
        XCTAssertEqual(resolved("https://d.ddinstagram.com/p/abc"), "https://www.instagram.com/p/abc")
        XCTAssertEqual(resolved("https://vm.tnktok.com/ZMabc/"), "https://vm.tiktok.com/ZMabc/")
        XCTAssertEqual(resolved("https://www.tnktok.com/@a/video/123456789"), "https://www.tiktok.com/@a/video/123456789")
        XCTAssertEqual(resolved("https://fxtwitter.com/user/status/123"), "https://x.com/user/status/123")
        XCTAssertEqual(resolved("https://d.fxtwitter.com/user/status/123"), "https://x.com/user/status/123")
        XCTAssertEqual(resolved("http://hitlerx.com/user/status/123"), "https://x.com/user/status/123")
        XCTAssertEqual(resolved("https://notfixupx.com/user/status/123"), "https://notfixupx.com/user/status/123")
        XCTAssertEqual(resolved("https://x.com/user"), "https://x.com/user")
        XCTAssertEqual(GGLinkMirrors.resolve(URL(string: "https://fixupx.com/u/status/1")!, mirrors: { _ in [] }).absoluteString, "https://fixupx.com/u/status/1")
        // Through «Open in X»: a fixer's link opens the X app.
        XCTAssertEqual(link(resolved("https://fixupx.com/name/status/1839847348263263210")), "twitter://status?id=1839847348263263210")
        XCTAssertEqual(app(resolved("https://www.kkinstagram.com/reel/Chunk8-jurw/")), "instagram://media?id=2913440072144448240")
        XCTAssertEqual(app(resolved("https://tnktok.com/@a/video/7300000000000000001")), "snssdk1233://aweme/detail/7300000000000000001")
    }

    func testMirrorInput() {
        XCTAssertEqual(GGLinkMirrors.normalizedDomain(" HTTPS://www.KKInstagram.com/reel/x ", site: .instagram), "kkinstagram.com")
        XCTAssertEqual(GGLinkMirrors.normalizedDomain("hitlerx.com", site: .x), "hitlerx.com")
        XCTAssertNil(GGLinkMirrors.normalizedDomain("twitter.com", site: .x))
        XCTAssertNil(GGLinkMirrors.normalizedDomain("instagram.com", site: .instagram))
        XCTAssertNil(GGLinkMirrors.normalizedDomain("nodot", site: .tikTok))
        XCTAssertNil(GGLinkMirrors.normalizedDomain("bad_domain.com", site: .tikTok))
    }

    func testLeaveOtherDestinationsAlone() {
        for address in ["https://x.com.evil.org/u", "https://evil.org@youtube.com/watch?v=abc",
                        "https://x.com:444/name", "https://x.com/search?q=abc", "https://x.com/i/flow/login",
                        "https://x.com/name/status/123%26id=2", "https://x.com/na%2Fme", "https://youtu.be/",
                        "https://youtu.be/a/b", "ftp://youtube.com/watch?v=abc", "twitter://status?id=123"] {
            XCTAssertNil(link(address), address)
        }
    }
}
