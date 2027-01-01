import XCTest
import TelegramCore

final class OriginalContactNameTests: XCTestCase {
    func testOnlyAPersonsPageNamesThem() {
        XCTAssertEqual(OriginalContactName.fromPage(type: "telegram_user", title: " Pavel Durov\n"), "Pavel Durov")
        XCTAssertNil(OriginalContactName.fromPage(type: "telegram_channel", title: "Pavel Durov"))
        XCTAssertNil(OriginalContactName.fromPage(type: nil, title: "Pavel Durov"))
        XCTAssertNil(OriginalContactName.fromPage(type: "telegram_user", title: "Telegram: Contact @someone"))
        XCTAssertNil(OriginalContactName.fromPage(type: "telegram_user", title: "  "))
        XCTAssertNil(OriginalContactName.fromPage(type: "telegram_user", title: nil))
    }

    func testTheRowIsShownOnlyForAnotherName() {
        XCTAssertEqual(OriginalContactName.shown("Alexander", firstName: "Sasha", lastName: "Work"), "Alexander")
        XCTAssertNil(OriginalContactName.shown("Sasha  Work ", firstName: "Sasha", lastName: "Work"))
        XCTAssertNil(OriginalContactName.shown("Sasha", firstName: "Sasha", lastName: nil))
        XCTAssertNil(OriginalContactName.shown("Sasha", firstName: "Sasha", lastName: ""))
        XCTAssertEqual(OriginalContactName.shown("sasha", firstName: "Sasha", lastName: nil), "sasha")
        XCTAssertNil(OriginalContactName.shown("", firstName: "Sasha", lastName: nil))
        XCTAssertNil(OriginalContactName.shown(nil, firstName: "Sasha", lastName: nil))
    }
}
