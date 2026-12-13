import XCTest

/// Canned answer and the same editable composer as AskView. No live tools or model.
final class GenerativeUITests: XCTestCase {
    @MainActor
    func testSuggestionsBecomeDrafts() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-previewScreen"]
        app.launch()

        XCTAssertTrue(app.staticTexts["Weather"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS '24 C'")).firstMatch.exists)
        let followUp = app.buttons["See the weekend"]
        XCTAssertTrue(followUp.isHittable)
        let longPrompt = app.buttons["Compare the forecast for Istanbul and Ankara over the next 24 hours"]
        XCTAssertTrue(longPrompt.exists)
        XCTAssertLessThanOrEqual(longPrompt.frame.maxX, app.frame.maxX)

        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "generative-screen"
        shot.lifetime = .keepAlways
        add(shot)

        followUp.tap()
        let draft = app.descendants(matching: .any)["promptDraft"]
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertEqual(draft.value as? String, "See the weekend")
        XCTAssertFalse(app.buttons["Send"].exists)

        let next = app.buttons["Weather in Ankara"]
        if !next.isHittable { app.scrollViews.firstMatch.swipeUp() }
        next.tap()
        let keep = app.alerts.buttons["Keep draft"]
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
        keep.tap()
        XCTAssertEqual(draft.value as? String, "See the weekend")
        next.tap()
        let replace = app.alerts.buttons["Replace"]
        XCTAssertTrue(replace.waitForExistence(timeout: 5))
        replace.tap()
        XCTAssertEqual(draft.value as? String, "Weather in Ankara")
    }
}
