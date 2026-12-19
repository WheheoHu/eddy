import XCTest

@MainActor
final class MobileNavigationTests: XCTestCase {
    func testModesAndAddMenu() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["EDDY_UI_TEST_ID"] = UUID().uuidString
        app.launch()
        let segments = app.segmentedControls.buttons
        let phone = app.frame.width < 700
        XCTAssertTrue(app.buttons["Add"].waitForExistence(timeout: 15))
        app.buttons["Add"].tap()
        XCTAssertTrue(app.buttons["Web URL"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Video2Book Jobs"].exists)
        app.buttons["Web URL"].tap()
        XCTAssertTrue(app.textFields["Web URL"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        if phone {
            app.swipeRight()
        }
        XCTAssertTrue(segments["Library"].waitForExistence(timeout: 5))
        segments["Library"].tap()
        XCTAssertTrue(app.buttons["All Subscriptions"].waitForExistence(timeout: 5))
        app.buttons["All Subscriptions"].tap()
        XCTAssertTrue(segments["Covers"].waitForExistence(timeout: 5))
        segments["List"].tap()
        XCTAssertTrue(segments["List"].isSelected)
        if phone { app.buttons["Sidebar"].tap() }
        segments["Gallery"].tap()
        XCTAssertTrue(app.buttons["All Media"].waitForExistence(timeout: 5))
        app.buttons["Saved Media"].tap()
        XCTAssertTrue(app.buttons["Thumbnail Size"].waitForExistence(timeout: 5))
        if phone { app.swipeRight() }
        segments["Feeds"].tap()
        XCTAssertTrue(app.buttons["All Articles"].waitForExistence(timeout: 5))
        app.buttons["All Articles"].tap()
        XCTAssertTrue(segments["Starred"].waitForExistence(timeout: 5))
        segments["Unread"].tap()
        XCTAssertTrue(segments["Unread"].isSelected)
    }

    func testReaderSettingsAndSeparateAIProviders() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["EDDY_UI_TEST_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.buttons["Add"].waitForExistence(timeout: 15))
        if app.frame.width < 700 { app.swipeRight() }
        app.buttons["Settings"].firstMatch.tap()
        let choices = app.segmentedControls.buttons
        XCTAssertTrue(choices["System"].waitForExistence(timeout: 5))
        XCTAssertTrue(choices["Light"].exists)
        XCTAssertTrue(choices["Dark"].exists)
        for (role, field) in [("Translation", "Translate into"), ("Summaries", "Summarize in")] {
            let entry = app.buttons[role].firstMatch
            XCTAssertTrue(entry.waitForExistence(timeout: 5))
            entry.tap()
            XCTAssertTrue(app.textFields["API URL"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.textFields["Model ID"].exists)
            XCTAssertTrue(app.secureTextFields["API key"].exists)
            XCTAssertTrue(app.staticTexts[field].exists)
            XCTAssertFalse(app.buttons["Test"].isEnabled)
            // Both the presenting sheet and the provider editor have a
            // Close button. Save the empty setup in this isolated library.
            app.buttons["Save"].tap()
            XCTAssertTrue(app.textFields["API URL"].waitForNonExistence(timeout: 5))
        }
    }
}
