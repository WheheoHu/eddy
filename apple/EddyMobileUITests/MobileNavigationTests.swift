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
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertLessThan(settings.frame.midX, app.frame.width * 0.2)
        XCTAssertGreaterThan(settings.frame.midY, app.frame.height * 0.75)
        settings.tap()
        func open(_ name: String) {
            let entry = app.buttons[name].firstMatch
            if !entry.waitForExistence(timeout: 2) || !entry.isHittable { app.swipeUp() }
            XCTAssertTrue(entry.waitForExistence(timeout: 5))
            entry.tap()
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 5))
        }

        func back() {
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        }

        for (page, automatic) in [("App Appearance", "System"), ("Reader Appearance", "Auto")] {
            open(page)
            XCTAssertTrue(app.buttons[automatic].exists)
            XCTAssertTrue(app.buttons["Light"].exists)
            XCTAssertTrue(app.buttons["Dark"].exists)
            back()
        }
        open("Typography")
        XCTAssertTrue(app.sliders["Text size"].waitForExistence(timeout: 5))
        back()

        for (role, field) in [("Translation", "Translate into"), ("Summaries", "Summarize in")] {
            open(role)
            XCTAssertTrue(app.textFields["API URL"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.textFields["Model ID"].exists)
            XCTAssertTrue(app.secureTextFields["API key"].exists)
            XCTAssertTrue(app.staticTexts[field].exists)
            XCTAssertFalse(app.buttons["Test"].isEnabled)
            // Saving in Settings pops the provider editor and keeps Settings open.
            app.buttons["Save"].tap()
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        }
        open("Eddy Server")
        XCTAssertTrue(app.secureTextFields["Pairing code"].waitForExistence(timeout: 5))
        back()
        open("FreshRSS")
        XCTAssertTrue(app.secureTextFields["API password"].waitForExistence(timeout: 5))
        back()
        app.buttons["Close"].tap()
    }
}
