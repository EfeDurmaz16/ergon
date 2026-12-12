import XCTest

final class GoldenFlowUITests: XCTestCase {
    @MainActor
    func testReversibleEventRestoresFreeSlot() throws {
        #if DEBUG
            let app = XCUIApplication()
            app.launchArguments = ["-previewCalendar"]
            app.launch()

            let free = app.staticTexts["Free"]
            let event = app.staticTexts["Design review"]
            let add = app.buttons["Add sample event"]
            XCTAssertTrue(free.waitForExistence(timeout: 10))
            add.tap()
            XCTAssertTrue(event.waitForExistence(timeout: 5))
            XCTAssertFalse(free.exists)

            let undo = app.buttons["Undo"]
            XCTAssertTrue(undo.waitForExistence(timeout: 5))
            undo.tap()
            XCTAssertTrue(free.waitForExistence(timeout: 5))
            XCTAssertTrue(add.waitForExistence(timeout: 5))
            XCTAssertFalse(event.exists)
            XCTAssertFalse(undo.exists)
        #else
            throw XCTSkip("The sample calendar is available in debug builds only.")
        #endif
    }
}
