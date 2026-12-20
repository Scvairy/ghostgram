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

    func testLeaveOtherDestinationsAlone() {
        for address in ["https://x.com.evil.org/u", "https://evil.org@youtube.com/watch?v=abc",
                        "https://x.com:444/name", "https://x.com/search?q=abc", "https://x.com/i/flow/login",
                        "https://x.com/name/status/123%26id=2", "https://x.com/na%2Fme", "https://youtu.be/",
                        "https://youtu.be/a/b", "ftp://youtube.com/watch?v=abc", "twitter://status?id=123"] {
            XCTAssertNil(link(address), address)
        }
    }
}
