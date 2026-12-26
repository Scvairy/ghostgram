import XCTest

/// Opens every screen of the Ghostgram menu in the real app and fails if one crashes, never appears or comes
/// up empty. The account is made up and offline (GGUITestSupport.swift), so nothing has to log in.
final class GhostgramScreensUITests: XCTestCase {
    private var app: XCUIApplication!
    /// Where the walk is. After a crash XCTest itself reports only a lost connection.
    private var place: String?

    override func record(_ issue: XCTIssue) {
        var issue = issue
        if let place = self.place {
            issue.compactDescription = "\(place): \(issue.compactDescription)"
        }
        super.record(issue)
    }

    override func setUpWithError() throws {
        self.continueAfterFailure = false
        self.app = XCUIApplication()
        self.app.launchArguments = ["--ui-test", "--ui-test-signed-in", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        // Notifications and the like: the app asks after a login.
        self.addUIInterruptionMonitor(withDescription: "Permission") { alert in
            for title in ["Don’t Allow", "Don't Allow", "Not Now"] where alert.buttons[title].exists {
                alert.buttons[title].tap()
                return true
            }
            return false
        }
    }

    override func tearDownWithError() throws {
        if let run = self.testRun, run.totalFailureCount > 0 {
            self.attachScreenshot("failure")
        }
        self.app.terminate()
        self.app = nil
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: self.app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        self.add(attachment)
    }

    /// The list comes from the menu itself: a new category or tab is covered without a change here.
    func testEveryScreenOpens() throws {
        self.app.launchArguments.append("--ui-test-walk")
        self.app.launch()

        let next = self.app.buttons["gg.ui-test.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 60.0), "The app did not reach the chat list")

        func state() -> (number: Int, count: Int, name: String, id: String)? {
            guard let parts = (next.value as? String)?.split(separator: " "), parts.count == 3 else {
                return nil
            }
            let numbers = parts[0].split(separator: "/").compactMap { Int($0) }
            guard numbers.count == 2 else {
                return nil
            }
            return (numbers[0], numbers[1], String(parts[1]), String(parts[2]))
        }

        let count = try XCTUnwrap(state()).count
        // Six categories with tabs in each: fewer means that the menu was not registered.
        XCTAssertGreaterThan(count, 25)

        var previous = "the chat list"
        for number in 1 ... count {
            self.place = "Screen \(number) of \(count), the one after \(previous)"
            next.tap()
            let shown = NSPredicate(format: "value BEGINSWITH %@", "\(number)/\(count) shown ")
            let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: shown, object: next)], timeout: 15.0)
            XCTAssertEqual(self.app.state, .runningForeground, "The app crashed on screen \(number) of \(count)")
            XCTAssertEqual(result, .completed, "Screen \(number) of \(count) did not open: \(String(describing: next.value))")
            let id = try XCTUnwrap(state()).id
            self.place = "Screen \(number) of \(count), \(id)"
            previous = id
            XCTAssertTrue(self.app.buttons["Back"].firstMatch.waitForExistence(timeout: 5.0), "\(id) has no Back button")
            // Back, the button of the walk and at least one row or text of the screen's own.
            XCTAssertGreaterThan(self.app.buttons.count + self.app.staticTexts.count + self.app.switches.count + self.app.otherElements.matching(NSPredicate(format: "label != ''")).count, 3, "\(id) is empty")
            // The rows below the fold.
            self.app.swipeUp(velocity: .fast)
            XCTAssertEqual(self.app.state, .runningForeground, "The app crashed while \(id) scrolled")
            self.attachScreenshot(id)
        }
    }

    /// The way a person gets there: Settings, the Ghostgram row, each category and back.
    func testMenuOpensFromSettings() throws {
        self.app.launch()
        let settings = self.app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 60.0), "The app did not reach the chat list")
        settings.tap()

        let ghostgram = self.app.buttons["Ghostgram"].firstMatch
        XCTAssertTrue(ghostgram.waitForExistence(timeout: 10.0), "Settings have no Ghostgram row")
        ghostgram.tap()

        for title in ["Privacy", "Messages", "Media & Calls", "Appearance", "Security", "More"] {
            let category = self.app.buttons[title].firstMatch
            XCTAssertTrue(category.waitForExistence(timeout: 10.0), "No category \(title)")
            category.tap()
            XCTAssertTrue(self.app.textFields["Search settings"].waitForNonExistence(timeout: 10.0), "\(title) did not open")
            self.attachScreenshot(title)
            self.app.buttons["Back"].firstMatch.tap()
            XCTAssertTrue(self.app.textFields["Search settings"].waitForExistence(timeout: 10.0), "Back from \(title) did not return to the menu")
        }
    }
}
