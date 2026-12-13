import XCTest

@MainActor
final class Flow: XCTestCase {
    func testIndependentApproval() {
        continueAfterFailure = false
        let books = XCUIApplication(bundleIdentifier: "org.ergon.demo.Books")
        let assistant = XCUIApplication(bundleIdentifier: "org.ergon.demo.Assistant")
        for choice in ["Deny", "Expired", "Approve"] {
            let decision = choice == "Deny" ? "Deny" : "Approve"
            books.activate()
            XCTAssertTrue(books.staticTexts["Available to Assistant"].waitForExistence(timeout: 10))
            Thread.sleep(forTimeInterval: 0.6)  // Let the foreground poll refresh discovery.
            assistant.activate()
            let find = assistant.buttons["Find and bookmark"]
            XCTAssertTrue(find.waitForExistence(timeout: 4))
            find.tap()
            Thread.sleep(forTimeInterval: 0.5)
            books.activate()
            if !books.buttons[decision].waitForExistence(timeout: 2) {
                // iOS may suspend Assistant before it requests the bookmark.
                assistant.activate()
                Thread.sleep(forTimeInterval: 0.7)
                books.activate()
            }
            XCTAssertTrue(books.buttons[decision].waitForExistence(timeout: 5))
            capture("Confirmation")
            if choice == "Expired" { Thread.sleep(forTimeInterval: 31) }
            books.buttons[decision].tap()
            let title = choice == "Approve" ? "Swift by Example" : "No bookmarks yet"
            let saved = NSPredicate(format: "identifier == 'savedTitles' AND label == %@", title)
            XCTAssertTrue(books.descendants(matching: .any).matching(saved).firstMatch.waitForExistence(timeout: 4))
            capture("Books")
            assistant.activate()
            let expected = choice != "Approve" ? "Bookmark declined" : "Bookmarked Swift by Example"
            XCTAssertTrue(assistant.staticTexts[expected].waitForExistence(timeout: 4))
            capture("Assistant")
        }
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
