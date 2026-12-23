import UIKit
import XCTest

@MainActor
final class MobileNavigationTests: XCTestCase {
    @discardableResult
    private func capture(_ name: String, fullScreen: Bool = false) -> UIImage {
        let shot = fullScreen ? XCUIScreen.main.screenshot() : XCUIApplication().screenshot()
        let picture = XCTAttachment(screenshot: shot)
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
        return shot.image
    }

    #if compiler(>=6.4) && targetEnvironment(simulator)
    private func launchReader(withPDF: Bool = false, withNeighbor: Bool = false, dark: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["EDDY_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["EDDY_TEST_READER"] = "1"
        if withPDF { app.launchEnvironment["EDDY_TEST_READER_PDF"] = "1" }
        if withNeighbor { app.launchEnvironment["EDDY_TEST_READER_NEIGHBOR"] = "1" }
        app.launchArguments += ["-reader.appearance", "comfort", "-app.appearance", dark ? "dark" : "light"]
        app.launch()
        return app
    }

    private func checkBrowserChrome(_ app: XCUIApplication, halfFold: Bool, dark: Bool = true) throws {
        let host = app.staticTexts["reader.example.invalid"].firstMatch
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        let screen = app.windows.firstMatch.frame
        let name = (halfFold ? "HalfWeb" : "Web") + (dark ? "DarkChrome" : "LightChrome")
        let image = capture(name, fullScreen: true)
        // Draw in window points to account for screenshot scale and orientation.
        func check(_ area: String, x: CGFloat, y: CGFloat) throws {
            let point = CGPoint(x: x.rounded(), y: y.rounded())
            XCTAssertTrue(screen.contains(point))
            var rgba = [UInt8](repeating: 0, count: 4)
            try rgba.withUnsafeMutableBytes { bytes in
                let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                    bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                UIGraphicsPushContext(context)
                defer { UIGraphicsPopContext() }
                context.translateBy(x: 0, y: 1)
                context.scaleBy(x: 1, y: -1)
                image.draw(in: screen.offsetBy(dx: -point.x, dy: -point.y))
            }
            let rgb = rgba.prefix(3)
            print("\(name) \(area) at \(point) RGB \(Array(rgb))")
            XCTAssertEqual(rgba[3], 255)
            let range: ClosedRange<UInt8> = dark ? 12...60 : 240...255
            XCTAssertTrue(rgb.allSatisfy(range.contains), "\(name) \(area) got \(rgb)")
        }
        try check("header", x: host.frame.maxX + 32, y: host.frame.midY)
        if !halfFold {
            let focus = app.buttons["Focus"].firstMatch.frame
            let reader = app.buttons["Reader"].firstMatch.frame
            try check("rail", x: focus.midX, y: (focus.maxY + reader.minY) / 2)
        }
    }

    func testDuoBrowserLight() throws {
        guard #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge else {
            throw XCTSkip("Only on the Duo simulator")
        }
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let angle = hinge.angle
        let orientation = device.orientation
        defer { hinge.angle = angle; device.orientation = orientation }
        device.orientation = .portrait
        hinge.angle = .pi
        let app = launchReader(dark: false)
        let more = app.buttons["More actions"].firstMatch
        XCTAssertTrue(more.wait(for: \.isHittable, toEqual: true, timeout: 15))
        more.tap()
        app.buttons["Open in Eddy"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Site navigation"].firstMatch.waitForExistence(timeout: 5))
        try checkBrowserChrome(app, halfFold: false, dark: false)
    }

    func testDuoHalfFold() throws {
        guard #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge else {
            throw XCTSkip("Only on the Duo simulator")
        }
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let angle = hinge.angle
        let orientation = device.orientation
        defer { hinge.angle = angle; device.orientation = orientation }
        device.orientation = .portrait
        hinge.angle = .pi
        let app = launchReader()
        let focus = app.buttons["Focus"].firstMatch
        XCTAssertTrue(focus.waitForExistence(timeout: 15))
        let divider = app.descendants(matching: .any)["Duo.divider"].firstMatch
        let sources = app.descendants(matching: .any)["Duo.sidebarDivider"].firstMatch
        let sidebar = app.buttons["Sidebar"].firstMatch
        func adjust(_ grip: XCUIElement, by distance: CGFloat) {
            let start = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.15, thenDragTo: start.withOffset(CGVector(dx: distance, dy: 0)))
        }
        adjust(divider, by: 46)
        let width = divider.frame.midX
        sidebar.tap()
        XCTAssertTrue(sources.wait(for: \.isHittable, toEqual: true, timeout: 5))
        adjust(sources, by: 62)
        let sideWidth = sources.frame.midX
        hinge.angle = .pi / 2
        XCTAssertTrue(sources.waitForNonExistence(timeout: 5))
        let settings = app.buttons["Settings"].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 4)
        capture("HalfSources")
        XCTAssertTrue(settings)
        hinge.angle = .pi
        XCTAssertTrue(sources.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(sources.frame.midX, sideWidth, accuracy: 2)
        sidebar.tap()
        XCTAssertTrue(divider.wait(for: \.isHittable, toEqual: true, timeout: 5))
        hinge.angle = .pi / 2
        XCTAssertTrue(divider.waitForNonExistence(timeout: 5))
        XCTAssertTrue(focus.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(app.buttons["Search"].firstMatch.isHittable)
        capture("HalfLandscape")
        hinge.angle = .pi
        XCTAssertTrue(divider.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(divider.frame.midX, width, accuracy: 2)
        focus.tap()
        let show = app.buttons["Show list"].firstMatch
        XCTAssertTrue(show.wait(for: \.isHittable, toEqual: true, timeout: 5))
        hinge.angle = .pi / 2
        XCTAssertTrue(show.wait(for: \.isHittable, toEqual: true, timeout: 5))
        show.tap()
        XCTAssertTrue(focus.waitForExistence(timeout: 5))
        device.orientation = .landscapeLeft
        XCTAssertTrue(app.descendants(matching: .any)["Duo.trackpad"].firstMatch.waitForExistence(timeout: 5))
    }

    private func scrub(_ rail: XCUIElement, from start: CGFloat, to end: CGFloat) {
        func point(_ fraction: CGFloat) -> XCUICoordinate {
            rail.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: fraction))
        }
        point(start).press(forDuration: 0.1, thenDragTo: point(end))
    }

    private func position(_ rail: XCUIElement) -> Double {
        guard let value = rail.value as? String,
              let percent = Double(value.filter(\.isNumber)) else {
            XCTFail("Invalid scrubber value")
            return -1
        }
        return percent / 100
    }

    private func checkScrubber(_ rail: XCUIElement, beside pad: XCUIElement, app: XCUIApplication) {
        XCTAssertTrue(rail.isHittable)
        XCTAssertGreaterThan(rail.frame.minX, pad.frame.maxX)
        XCTAssertGreaterThan(rail.frame.height, rail.frame.width)
        XCTAssertGreaterThanOrEqual(rail.frame.width, 36)
        let numbers = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9]+(%| / [0-9]+)"))
        XCTAssertFalse(numbers.firstMatch.exists)
    }

    private func checkHalfSidebarMiddle(_ app: XCUIApplication) {
        let settings = app.buttons["Settings"].firstMatch
        let search = app.buttons["Search"].firstMatch
        let sidebar = app.buttons["Sidebar"].firstMatch
        XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(search.isHittable)
        XCTAssertTrue(sidebar.isHittable)
        XCTAssertGreaterThan(settings.frame.minY, app.frame.midY)
        XCTAssertGreaterThan(search.frame.minY, app.frame.midY)
        XCTAssertLessThan(settings.frame.midX, app.frame.midX)
        XCTAssertGreaterThan(search.frame.midX, app.frame.midX)
        XCTAssertLessThan(settings.frame.maxX, sidebar.frame.minX)
        let pad = app.descendants(matching: .any)["Duo.trackpad"].firstMatch
        XCTAssertFalse(pad.exists && pad.isHittable)
        XCTAssertFalse(app.descendants(matching: .any)["Duo.padDivider"].firstMatch.exists)
    }

    func testDuoHalfFoldWithoutArticle() throws {
        guard #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge else {
            throw XCTSkip("Only on the Duo simulator")
        }
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let angle = hinge.angle
        let orientation = device.orientation
        defer { hinge.angle = angle; device.orientation = orientation }
        device.orientation = .landscapeLeft
        hinge.angle = .pi / 2
        let app = XCUIApplication()
        app.launchEnvironment["EDDY_UI_TEST_ID"] = UUID().uuidString
        app.launch()
        let empty = app.staticTexts["Select an Article"].firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 15))
        XCTAssertLessThan(empty.frame.midY, app.frame.midY)
        capture("HalfEmptySidebarMiddle", fullScreen: true)
        checkHalfSidebarMiddle(app)
        let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.75))
        start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: -150, dy: 0)))
        let grip = app.descendants(matching: .any)["Duo.padDivider"].firstMatch
        XCTAssertTrue(grip.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(app.buttons["Settings"].firstMatch.isHittable)
        XCTAssertTrue(app.buttons["Search"].firstMatch.isHittable)
        capture("HalfEmptyTrackpad", fullScreen: true)
    }

    func testDuoHalfFoldNavigation() throws {
        guard #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge else {
            throw XCTSkip("Only on the Duo simulator")
        }
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let angle = hinge.angle
        let orientation = device.orientation
        defer { hinge.angle = angle; device.orientation = orientation }
        device.orientation = .landscapeLeft
        hinge.angle = .pi / 2
        let app = launchReader()
        let pad = app.descendants(matching: .any)["Duo.trackpad"].firstMatch
        let grip = app.descendants(matching: .any)["Duo.padDivider"].firstMatch
        let sidebar = app.buttons["Sidebar"].firstMatch
        let text = app.textViews.firstMatch
        func checkPad() {
            XCTAssertTrue(pad.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertTrue(grip.isHittable)
            XCTAssertTrue(sidebar.isHittable)
            XCTAssertTrue(app.buttons["Search"].firstMatch.isHittable)
            XCTAssertFalse(app.buttons["Settings"].firstMatch.isHittable)
        }
        func dragMiddle(by delta: CGFloat) {
            // Window coordinates target the unfolded display. The application
            // coordinate can send the gesture to the inactive cover display.
            let window = app.windows.firstMatch
            let x = (sidebar.frame.midX + app.buttons["Search"].firstMatch.frame.midX) / 2
            let start = window.coordinate(withNormalizedOffset: CGVector(dx: x / window.frame.width, dy: 0.8))
            start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: delta, dy: 0)))
        }
        XCTAssertTrue(pad.waitForExistence(timeout: 15))
        checkPad()
        dragMiddle(by: 180)
        checkHalfSidebarMiddle(app)
        capture("HalfSidebarMiddle", fullScreen: true)
        XCTAssertTrue(text.isHittable)
        XCTAssertLessThan(text.frame.midY, app.frame.midY)
        dragMiddle(by: -180)
        checkPad()
        sidebar.tap()
        checkHalfSidebarMiddle(app)
        sidebar.tap()
        checkPad()
        sidebar.tap()
        app.buttons["Starred"].firstMatch.tap()
        checkHalfSidebarMiddle(app)
        XCTAssertTrue(text.isHittable)
        app.buttons["All Articles"].firstMatch.tap()
        let article = app.buttons.matching(NSPredicate(format: "label CONTAINS 'A quiet walk'")).firstMatch
        XCTAssertTrue(article.wait(for: \.isHittable, toEqual: true, timeout: 5))
        article.tap()
        checkPad()
    }

    func testDuoHalfFoldTrackpad() throws {
        guard #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge else {
            throw XCTSkip("Only on the Duo simulator")
        }
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let angle = hinge.angle
        let orientation = device.orientation
        defer { hinge.angle = angle; device.orientation = orientation }
        device.orientation = .landscapeLeft
        hinge.angle = .pi / 2
        let app = launchReader(withNeighbor: true)
        let pad = app.descendants(matching: .any)["Duo.trackpad"].firstMatch
        let grip = app.descendants(matching: .any)["Duo.padDivider"].firstMatch
        let slider = app.descendants(matching: .any)["Duo.scrubber"].firstMatch
        let progress = app.descendants(matching: .any)["Duo.progress"].firstMatch
        XCTAssertTrue(pad.wait(for: \.isHittable, toEqual: true, timeout: 15))
        checkScrubber(slider, beside: pad, app: app)
        XCTAssertGreaterThan(pad.frame.minY, app.frame.midY)
        XCTAssertGreaterThan(app.buttons["Summary"].firstMatch.frame.minY, app.frame.midY)
        capture("HalfPortrait")
        // Pull past the top to a single-screen article. Its measured viewport
        // completes it immediately, so the opposite pull returns to the start.
        func pull(from: CGFloat, to: CGFloat) {
            let start = pad.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
            let end = pad.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to))
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.4)
        }
        pull(from: 0.1, to: 0.88)
        wait(for: [expectation(for: NSPredicate(format: "value == 'Completed'"), evaluatedWith: progress)], timeout: 5)
        capture("HalfShortArticle")
        pull(from: 0.88, to: 0.1)
        wait(for: [expectation(for: NSPredicate(format: "value == %@", "0%"), evaluatedWith: slider)], timeout: 5)
        func scroll() {
            let start = pad.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
            let end = pad.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.16))
            start.press(forDuration: 0.05, thenDragTo: end)
            pad.tap()
        }
        let initial = position(slider)
        scroll()
        XCTAssertGreaterThan(position(slider), initial)
        scrub(slider, from: 0.3, to: 0.01)
        XCTAssertEqual(position(slider), 0, accuracy: 0.02)
        scrub(slider, from: 0.05, to: 0.5)
        let saved = position(slider)
        XCTAssertTrue((0.35...0.65).contains(saved))
        XCTAssertEqual(progress.value as? String, Double(saved).formatted(.percent.precision(.fractionLength(0))))
        progress.press(forDuration: 0.8)
        let markRead = app.buttons["Mark as Read"].firstMatch
        XCTAssertTrue(markRead.waitForExistence(timeout: 3))
        capture("HalfConfirm")
        pad.tap()
        XCTAssertTrue(markRead.waitForNonExistence(timeout: 3))
        let x = grip.frame.midX
        let middle = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let distance: CGFloat = x < app.frame.midX ? 50 : -50
        middle.press(forDuration: 0.15, thenDragTo: middle.withOffset(CGVector(dx: distance, dy: 0)))
        XCTAssertEqual(grip.frame.midX, x + distance, accuracy: 5)
        let resized = grip.frame.midX
        XCTAssertEqual(position(slider), saved, accuracy: 0.02)
        app.buttons["More actions"].firstMatch.tap()
        app.buttons["Open in Eddy"].firstMatch.tap()
        let close = app.buttons["Close"].firstMatch
        XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(app.staticTexts["Site navigation"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(close.frame.minY, app.frame.midY)
        let webStart = position(slider)
        scroll()
        XCTAssertGreaterThan(position(slider), webStart)
        capture("HalfWeb")
        try checkBrowserChrome(app, halfFold: true)
        close.tap()
        XCTAssertTrue(app.buttons["Summary"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(position(slider), saved, accuracy: 0.02)
        hinge.angle = .pi
        XCTAssertTrue(pad.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Reader.progress"].firstMatch.waitForExistence(timeout: 5))
        capture("FlatPortrait")
        hinge.angle = .pi / 2
        XCTAssertTrue(grip.waitForExistence(timeout: 5))
        XCTAssertEqual(grip.frame.midX, resized, accuracy: 2)
        capture("HalfRestored")
        XCTAssertEqual(position(slider), saved, accuracy: 0.05)
    }

    func testDuoHalfFoldPDF() throws {
        guard #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge else {
            throw XCTSkip("Only on the Duo simulator")
        }
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let angle = hinge.angle
        let orientation = device.orientation
        defer { hinge.angle = angle; device.orientation = orientation }
        device.orientation = .landscapeLeft
        hinge.angle = .pi / 2
        let app = launchReader(withPDF: true)
        let pad = app.descendants(matching: .any)["Duo.trackpad"].firstMatch
        let slider = app.descendants(matching: .any)["Duo.scrubber"].firstMatch
        let notes = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Field Notes'")).firstMatch
        XCTAssertTrue(pad.wait(for: \.isHittable, toEqual: true, timeout: 15))
        XCTAssertTrue(notes.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertLessThan(notes.frame.midX, app.frame.midX)
        XCTAssertGreaterThan(notes.frame.minY, app.frame.midY)
        capture("HalfList")
        notes.tap()
        let completion = app.descendants(matching: .any)["Duo.progress"].firstMatch
        let loaded = expectation(for: NSPredicate(format: "value == '1 / 4'"), evaluatedWith: slider)
        wait(for: [loaded], timeout: 5)
        for _ in 0..<3 where slider.value as? String == "1 / 4" {
            pad.swipeUp(velocity: .fast)
        }
        capture("PDFScroll")
        let scrolled = expectation(for: NSPredicate(format: "value != '1 / 4'"), evaluatedWith: slider)
        wait(for: [scrolled], timeout: 5)
        pad.tap()
        checkScrubber(slider, beside: pad, app: app)
        scrub(slider, from: 0.6, to: 0.02)
        XCTAssertEqual(slider.value as? String, "1 / 4")
        scrub(slider, from: 0.05, to: 0.68)
        XCTAssertEqual(slider.value as? String, "3 / 4")
        capture("HalfPDF")
        completion.press(forDuration: 0.8)
        let mark = app.buttons["Mark as Read"].firstMatch
        XCTAssertTrue(mark.waitForExistence(timeout: 3))
        XCTAssertLessThan(mark.frame.maxX, app.frame.maxX)
        pad.tap()
        XCTAssertTrue(mark.waitForNonExistence(timeout: 3))
        hinge.angle = .pi
        XCTAssertTrue(pad.waitForNonExistence(timeout: 5))
        hinge.angle = .pi / 2
        XCTAssertTrue(pad.waitForExistence(timeout: 5))
        XCTAssertEqual(slider.value as? String, "3 / 4")
        let article = app.buttons.matching(NSPredicate(format: "label CONTAINS 'A quiet walk'")).firstMatch
        article.tap()
        XCTAssertTrue(app.buttons["Summary"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(pad.isHittable)
        XCTAssertEqual(position(slider), 0, accuracy: 0.01)
    }

    private func checkMiddlePane(_ app: XCUIApplication, divider: XCUIElement) {
        let picker = app.segmentedControls.containing(.button, identifier: "Reading").firstMatch
        // In the reversed orientation XCUIApplication reports portrait
        // bounds. Its window and the control frames are in landscape.
        let screen = app.windows.firstMatch.frame
        let controls = ["Sidebar", "Search", "List.markAllRead", "Add"].map { app.buttons[$0].firstMatch }
        for control in controls + [picker] {
            XCTAssertTrue(control.isHittable, control.description)
            let frame = control.frame
            XCTAssertTrue(screen.insetBy(dx: 1, dy: 1).contains(frame), "\(control) \(screen)")
            XCTAssertLessThan(frame.maxX, divider.frame.midX)
        }
        for title in ["Starred", "Unread", "Reading", "All"] {
            let button = picker.buttons[title].firstMatch
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.width, 40)
        }
    }

    func testDuoMiddlePaneRotation() throws {
        guard #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge else {
            throw XCTSkip("Only on the Duo simulator")
        }
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let angle = hinge.angle
        let orientation = device.orientation
        defer { hinge.angle = angle; device.orientation = orientation }
        device.orientation = .portrait
        hinge.angle = .pi
        let app = launchReader()
        let focus = app.buttons["Focus"].firstMatch
        let divider = app.descendants(matching: .any)["Duo.divider"].firstMatch
        XCTAssertTrue(focus.wait(for: \.isHittable, toEqual: true, timeout: 15))
        XCTAssertGreaterThan(focus.frame.midX, app.frame.midX)
        checkMiddlePane(app, divider: divider)
        device.orientation = .portraitUpsideDown
        // The device rotates 180 degrees. UIKit may keep its vertical bar
        // on the trailing edge on both sides of a flat inner display.
        XCTAssertTrue(focus.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let screen = app.windows.firstMatch.frame
        XCTAssertGreaterThan(screen.width, screen.height)
        XCTAssertLessThan(min(focus.frame.midX, screen.maxX - focus.frame.midX), 64)
        capture("MiddleFlipped", fullScreen: true)
        checkMiddlePane(app, divider: divider)
    }

    func testDuoReaderInteractions() throws {
        guard #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge else {
            throw XCTSkip("Only on the Duo simulator")
        }
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let angle = hinge.angle
        let orientation = device.orientation
        defer { hinge.angle = angle; device.orientation = orientation }
        device.orientation = .portrait
        hinge.angle = .pi
        let app = launchReader()
        let progress = app.buttons["Reader.progress"].firstMatch
        let markRead = app.buttons["Mark as Read"].firstMatch
        let focus = app.buttons["Focus"].firstMatch
        let summary = app.buttons["Summary"].firstMatch
        let outside = app.buttons["Search"].firstMatch
        XCTAssertTrue(focus.waitForExistence(timeout: 15))
        let divider = app.descendants(matching: .any)["Duo.divider"].firstMatch
        checkMiddlePane(app, divider: divider)
        capture("MiddleDefault", fullScreen: true)
        let original = progress.frame
        progress.press(forDuration: 0.8)
        XCTAssertTrue(markRead.waitForExistence(timeout: 3))
        capture("Confirm")
        XCTAssertEqual(markRead.frame.midY, original.midY, accuracy: 3)
        XCTAssertEqual(markRead.frame.maxX, original.maxX, accuracy: 3)
        outside.tap()
        XCTAssertTrue(markRead.waitForNonExistence(timeout: 3))
        func point(_ x: CGFloat, _ y: CGFloat = 0.5) -> XCUICoordinate {
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
        }
        let initialProgress = progress.value as? String
        point(0.67, 0.75).press(forDuration: 0.05, thenDragTo: point(0.67, 0.3))
        XCTAssertTrue(summary.isHittable)
        XCTAssertNotEqual(initialProgress, progress.value as? String)
        focus.tap()
        XCTAssertTrue(app.buttons["Show list"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Search"].firstMatch.isHittable)
        capture("Focus")
        XCTAssertTrue(app.buttons["Show list"].isHittable)
        point(0.32).press(forDuration: 0.05, thenDragTo: point(0.7))
        XCTAssertTrue(focus.waitForExistence(timeout: 5))
        XCTAssertTrue(divider.waitForExistence(timeout: 5))
        let before = divider.frame.midX
        let delta: CGFloat = before > 405 ? -65 : 65
        let handle = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        handle.press(forDuration: 0.2, thenDragTo: handle.withOffset(CGVector(dx: delta, dy: 0)),
                     withVelocity: .slow, thenHoldForDuration: 2)
        capture("Resized")
        let resized = divider.frame.midX
        XCTAssertEqual(resized - before, delta, accuracy: 8)
        let resizedProgress = progress.value as? String
        XCTAssertNotEqual(resizedProgress, initialProgress)
        point(0.07).press(forDuration: 0.05, thenDragTo: point(0.28))
        let settingsButton = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settingsButton.wait(for: \.isHittable, toEqual: true, timeout: 5))
        capture("Sidebar")
        XCTAssertFalse(divider.isHittable)
        XCTAssertFalse(progress.isHittable)
        XCTAssertEqual(app.buttons["Search"].firstMatch.frame.midX, original.midX, accuracy: 3)
        XCTAssertEqual(app.buttons["List.markAllRead"].firstMatch.frame.midX, original.midX, accuracy: 3)
        XCTAssertEqual(app.buttons["Add"].firstMatch.frame.midX, original.midX, accuracy: 3)
        let sidebarDivider = app.descendants(matching: .any)["Duo.sidebarDivider"].firstMatch
        XCTAssertLessThan(settingsButton.frame.maxX, sidebarDivider.frame.midX)
        point(0.77).press(forDuration: 0.05, thenDragTo: point(0.57))
        XCTAssertFalse(settingsButton.isHittable)
        XCTAssertEqual(divider.frame.midX, resized, accuracy: 3)
        point(0.26).press(forDuration: 0.05, thenDragTo: point(0.05))
        XCTAssertTrue(app.buttons["Show list"].waitForExistence(timeout: 5))
        point(0.08).press(forDuration: 0.05, thenDragTo: point(0.42))
        XCTAssertTrue(focus.waitForExistence(timeout: 5))
        XCTAssertEqual(divider.frame.midX, resized, accuracy: 3)
        let grip = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grip.press(forDuration: 0.15, thenDragTo: point(0.2))
        XCTAssertTrue(app.buttons["Show list"].waitForExistence(timeout: 5))
        XCTAssertFalse(divider.isHittable)
        app.buttons["Show list"].tap()
        XCTAssertTrue(focus.waitForExistence(timeout: 5))
        XCTAssertEqual(divider.frame.midX, resized, accuracy: 3)
        let savedProgress = progress.value as? String
        capture("Reopened")
        XCTAssertEqual(savedProgress, resizedProgress)
        app.buttons["More actions"].firstMatch.tap()
        let open = app.buttons["Open in Eddy"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        let close = app.buttons["Close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Reader"].firstMatch.exists)
        XCTAssertTrue(app.buttons["Search"].firstMatch.isHittable)
        XCTAssertFalse(progress.exists)
        let navigation = app.staticTexts["Site navigation"].firstMatch
        XCTAssertTrue(navigation.waitForExistence(timeout: 5))
        app.buttons["Reader"].firstMatch.tap()
        XCTAssertTrue(navigation.waitForNonExistence(timeout: 5))
        XCTAssertEqual(close.frame.midX, original.midX, accuracy: 3)
        capture("Web")
        try checkBrowserChrome(app, halfFold: false)
        focus.tap()
        XCTAssertTrue(app.buttons["Show list"].waitForExistence(timeout: 5))
        point(0.02).press(forDuration: 0.05, thenDragTo: point(0.45))
        XCTAssertTrue(focus.waitForExistence(timeout: 5))
        XCTAssertTrue(close.isHittable)
        close.tap()
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        XCTAssertEqual(divider.frame.midX, resized, accuracy: 3)
        XCTAssertEqual(progress.value as? String, savedProgress)
        capture("Returned")
        progress.press(forDuration: 0.8)
        XCTAssertTrue(markRead.waitForExistence(timeout: 3))
        markRead.tap()
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        XCTAssertEqual(progress.value as? String, "Completed")

        let initial = divider.frame.midX
        let center = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.press(forDuration: 0.15, thenDragTo: center.withOffset(CGVector(dx: 336 - initial, dy: 0)))
        XCTAssertEqual(divider.frame.midX, 336, accuracy: 5)
        checkMiddlePane(app, divider: divider)
        capture("MiddleMinimum", fullScreen: true)

        func pullPastMinimum(_ overshoot: CGFloat) {
            let start = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let end = start.withOffset(CGVector(dx: 332 - overshoot - divider.frame.midX, dy: 0))
            start.press(forDuration: 0.15, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.9)
        }
        pullPastMinimum(35)
        XCTAssertTrue(focus.isHittable)
        XCTAssertEqual(divider.frame.midX, 332, accuracy: 2)
        pullPastMinimum(110)
        XCTAssertTrue(app.buttons["Show list"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(divider.isHittable)
    }

    func testDuoSidebarWidthAndFold() throws {
        guard #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge else {
            throw XCTSkip("Only on the Duo simulator")
        }
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let angle = hinge.angle
        let orientation = device.orientation
        defer { hinge.angle = angle; device.orientation = orientation }
        device.orientation = .portrait
        hinge.angle = .pi
        let app = launchReader()
        let progress = app.buttons["Reader.progress"].firstMatch
        let list = app.descendants(matching: .any)["Duo.divider"].firstMatch
        let side = app.descendants(matching: .any)["Duo.sidebarDivider"].firstMatch
        let sidebar = app.buttons["Sidebar"].firstMatch
        XCTAssertTrue(progress.wait(for: \.isHittable, toEqual: true, timeout: 15))
        let listWidth = list.frame.midX
        sidebar.tap()
        XCTAssertTrue(side.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertGreaterThanOrEqual(side.frame.midX, 320)

        func resize(to x: CGFloat) {
            let grip = side.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let end = grip.withOffset(CGVector(dx: x - side.frame.midX, dy: 0))
            grip.press(forDuration: 0.15, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.4)
        }
        resize(to: 220)
        XCTAssertEqual(side.frame.midX, 320, accuracy: 2)
        XCTAssertTrue(app.buttons["Settings"].firstMatch.isHittable)
        XCTAssertTrue(app.buttons["Add from Sidebar"].firstMatch.isHittable)
        let modes = app.segmentedControls.buttons["Library"].firstMatch
        XCTAssertGreaterThan(modes.frame.width, 50)
        capture("SidebarMinimum")
        resize(to: 398)
        XCTAssertEqual(side.frame.midX, 398, accuracy: 5)
        let resized = side.frame.midX
        capture("SidebarWider")
        sidebar.tap()
        XCTAssertTrue(list.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(list.frame.midX, listWidth, accuracy: 2)
        sidebar.tap()
        XCTAssertTrue(side.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(side.frame.midX, resized, accuracy: 2)

        // An open article still sits behind the two navigation panes.
        // Fold directly onto the list and verify the reader remains reachable.
        hinge.angle = 0
        XCTAssertTrue(side.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Search"].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(app.buttons["List.markAllRead"].firstMatch.isHittable)
        XCTAssertFalse(progress.isHittable)
        XCTAssertFalse(app.buttons["Settings"].firstMatch.isHittable)
        capture("FoldedToList")

        // Reopen the sidebar on the cover. Unfolding should keep both
        // navigation panes in front, with the previously chosen width.
        app.swipeRight()
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 5))
        capture("CoverSidebar")
        hinge.angle = .pi
        XCTAssertTrue(side.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(side.frame.midX, resized, accuracy: 2)
        XCTAssertLessThan(settings.frame.maxX, side.frame.midX)
        XCTAssertGreaterThan(app.buttons["Search"].firstMatch.frame.minX, side.frame.midX)
        XCTAssertFalse(progress.isHittable)
        capture("UnfoldedFromSidebar")
        hinge.angle = 0
        XCTAssertTrue(side.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Search"].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(settings.isHittable)
        app.swipeLeft()
        XCTAssertTrue(progress.wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    func testDuoUnfoldSidebarWithoutArticle() throws {
        guard #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge else {
            throw XCTSkip("Only on the Duo simulator")
        }
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let angle = hinge.angle
        let orientation = device.orientation
        defer { hinge.angle = angle; device.orientation = orientation }
        device.orientation = .portrait
        hinge.angle = 0
        let app = XCUIApplication()
        app.launchEnvironment["EDDY_UI_TEST_ID"] = UUID().uuidString
        app.launch()
        let sidebar = app.buttons["Sidebar"].firstMatch
        XCTAssertTrue(sidebar.wait(for: \.isHittable, toEqual: true, timeout: 15))
        sidebar.tap()
        XCTAssertTrue(app.buttons["Show list"].firstMatch.waitForExistence(timeout: 5))
        hinge.angle = .pi
        let side = app.descendants(matching: .any)["Duo.sidebarDivider"].firstMatch
        let ready = side.wait(for: \.isHittable, toEqual: true, timeout: 8)
        capture("UnfoldedEmpty")
        XCTAssertTrue(ready)
        XCTAssertTrue(app.buttons["Add from Sidebar"].firstMatch.isHittable)
        XCTAssertTrue(app.buttons["Search"].firstMatch.isHittable)
        sidebar.tap()
        XCTAssertTrue(app.descendants(matching: .any)["Duo.divider"].firstMatch.waitForExistence(timeout: 5))
    }

    func testDuoFoldAndFocus() throws {
        guard #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge else {
            throw XCTSkip("Only on the Duo simulator")
        }
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let angle = hinge.angle
        let orientation = device.orientation
        defer { hinge.angle = angle; device.orientation = orientation }
        device.orientation = .portrait
        hinge.angle = 0
        let app = launchReader()
        let translate = app.buttons["Translate"].firstMatch
        let progress = app.buttons["Reader.progress"].firstMatch
        func checkBar(belowStatus navigation: String) {
            let first = app.buttons[navigation].firstMatch
            let more = app.buttons["More actions"].firstMatch
            let screen = app.frame
            let axis = translate.frame.midX
            // A second column inside the safe area was tappable but put
            // these controls over 100 points away from the display edge.
            XCTAssertLessThan(min(axis - screen.minX, screen.maxX - axis), 64)
            if screen.height > 500 {
                XCTAssertGreaterThan(first.frame.minY, screen.minY + 80)
            }
            for item in [first, translate, progress, more] {
                XCTAssertTrue(item.isHittable)
                XCTAssertEqual(item.frame.midX, axis, accuracy: 2)
                XCTAssertEqual(item.frame.width, first.frame.width, accuracy: 2)
                XCTAssertEqual(item.frame.height, first.frame.height, accuracy: 2)
            }
            XCTAssertLessThan(first.frame.maxY, translate.frame.minY)
            XCTAssertLessThan(translate.frame.maxY, more.frame.minY)
            XCTAssertLessThanOrEqual(more.frame.maxY, screen.maxY)
        }
        XCTAssertTrue(translate.waitForExistence(timeout: 15))
        capture("Outer")
        checkBar(belowStatus: "Back to list")
        let summary = app.buttons["Summary"].firstMatch
        XCTAssertTrue(summary.isHittable)
        app.swipeUp()
        XCTAssertTrue(summary.isHittable)
        progress.tap()
        XCTAssertTrue(summary.isHittable)
        checkBar(belowStatus: "Back to list")
        capture("Pinned")
        progress.press(forDuration: 0.8)
        let markRead = app.buttons["Mark as Read"].firstMatch
        XCTAssertTrue(markRead.waitForExistence(timeout: 3))
        let outside = app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.1))
        outside.tap()
        XCTAssertTrue(markRead.waitForNonExistence(timeout: 3))
        XCTAssertTrue(summary.isHittable)
        translate.press(forDuration: 0.8)
        let settings = app.buttons["Translation Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 3))
        outside.tap()
        XCTAssertTrue(settings.waitForNonExistence(timeout: 3))
        hinge.angle = .pi
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        let focus = app.buttons["Focus"].firstMatch
        XCTAssertTrue(focus.waitForExistence(timeout: 10))
        capture("Unfolded")
        checkBar(belowStatus: "Focus")
        XCTAssertFalse(app.buttons["Sources"].firstMatch.exists)
        device.orientation = .landscapeLeft
        XCTAssertTrue(focus.waitForNonExistence(timeout: 5))
        XCTAssertTrue(translate.isHittable)
        capture("Portrait", fullScreen: true)
        let back = app.buttons["Back to list"].firstMatch
        XCTAssertLessThan(back.frame.midY, 50)
        XCTAssertLessThan(app.buttons["More actions"].firstMatch.frame.maxX, app.frame.maxX - 120)
        back.tap()
        let search = app.buttons["Search"].firstMatch
        XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertLessThan(search.frame.midY, 50)
        XCTAssertLessThan(search.frame.maxX, app.frame.maxX - 120)
        capture("PortraitList", fullScreen: true)
        app.swipeLeft()
        XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 5))
        hinge.angle = 0
        // Wait for the cover's scrollable rail. The outgoing horizontal
        // toolbar can still expose a button with an invalid frame mid-fold.
        let more = app.scrollViews.buttons["More actions"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        XCTAssertTrue(more.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(translate.waitForExistence(timeout: 10))
        XCTAssertTrue(translate.isHittable)
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        checkBar(belowStatus: "Back to list")
        let left = translate.frame.midX < app.frame.midX
        capture("OuterLandscape", fullScreen: true)
        device.orientation = .landscapeRight
        XCTAssertTrue(more.wait(for: \.isHittable, toEqual: true, timeout: 5))
        checkBar(belowStatus: "Back to list")
        XCTAssertNotEqual(translate.frame.midX < app.frame.midX, left)
        capture("OuterFlipped", fullScreen: true)
        device.orientation = .portrait
        XCTAssertTrue(app.buttons["Back to list"].firstMatch.waitForExistence(timeout: 5))
        checkBar(belowStatus: "Back to list")
    }
    #endif

    private var onDuo: Bool {
        #if compiler(>=6.4) && targetEnvironment(simulator)
        if #available(iOS 27.1, *) { return XCUIDevice.shared.hinge != nil }
        #endif
        return false
    }

    // Regular phone tests start on the outer display. The same physical
    // orientation maps to a different interface orientation when unfolded.
    private func startOnPhoneDisplay() {
        #if compiler(>=6.4) && targetEnvironment(simulator)
        if #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge {
            hinge.angle = 0
            XCUIDevice.shared.orientation = .portrait
        }
        #endif
    }

    func testLibrarySearchKeepsQueryOnRotationAndCloses() {
        startOnPhoneDisplay()
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["EDDY_UI_TEST_ID"] = UUID().uuidString
        app.launch()
        defer { XCUIDevice.shared.orientation = .portrait }
        let search = app.buttons["Search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        search.tap()
        let field = app.textFields["Search all articles and books"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("lighthouse")
        XCTAssertTrue(app.staticTexts["No matches"].waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "lighthouse")
        let close = app.buttons["Close Search"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
    }

    private func selectUnread(in app: XCUIApplication) {
        if onDuo {
            // UIKit reports the unrotated segment frame on the vertical rail.
            let picker = app.segmentedControls.containing(.button, identifier: "Reading").firstMatch
            picker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.375)).tap()
        } else {
            app.segmentedControls.buttons["Unread"].tap()
        }
    }

    func testRotationKeepsListFilterAndControls() {
        startOnPhoneDisplay()
        continueAfterFailure = false
        let device = XCUIDevice.shared
        defer { device.orientation = .portrait }
        device.orientation = .portrait
        let app = XCUIApplication()
        app.launchEnvironment["EDDY_UI_TEST_ID"] = UUID().uuidString
        app.launch()
        let unread = app.segmentedControls.buttons["Unread"]
        XCTAssertTrue(unread.waitForExistence(timeout: 15))
        selectUnread(in: app)
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight, .portrait] {
            device.orientation = orientation
            XCTAssertEqual(app.frame.width > app.frame.height, orientation.isLandscape)
            XCTAssertTrue(unread.waitForExistence(timeout: 5))
            XCTAssertTrue(unread.isSelected)
            if !onDuo { XCTAssertTrue(unread.isHittable) }
            XCTAssertTrue(app.buttons["Add"].isHittable)
            if onDuo {
                let all = app.segmentedControls.buttons["All"]
                let star = app.segmentedControls.buttons["Starred"]
                let reading = app.segmentedControls.buttons["Reading"]
                // UIKit reports segment frames along the original horizontal
                // axis. Check the visible control and tap the actual end slots.
                let picker = app.segmentedControls.containing(.button, identifier: "Reading").firstMatch
                if orientation == .landscapeLeft { capture("ListLandscape", fullScreen: true) }
                XCTAssertGreaterThanOrEqual(picker.frame.height, 160)
                XCTAssertLessThan(picker.frame.maxY, app.buttons["List.markAllRead"].frame.minY)
                for (index, segment) in [(0, star), (2, reading), (3, all), (1, unread)] {
                    picker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: (CGFloat(index) + 0.5) / 4)).tap()
                    XCTAssertTrue(segment.isSelected)
                }
            }
        }
    }

    func testModesAndAddMenu() {
        startOnPhoneDisplay()
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["EDDY_UI_TEST_ID"] = UUID().uuidString
        app.launch()
        let segments = app.segmentedControls.buttons
        let phone = app.frame.width < 700
        XCTAssertTrue(app.buttons["Add"].waitForExistence(timeout: 15))
        let listAddFrame = app.buttons["Add"].frame
        let mark = app.buttons["List.markAllRead"]
        XCTAssertTrue(mark.isHittable)
        let vertical = onDuo
        if vertical {
            XCTAssertEqual(mark.frame.midX, listAddFrame.midX, accuracy: 2)
            XCTAssertGreaterThan(mark.frame.midX, app.frame.maxX - 64)
        } else {
            XCTAssertEqual(mark.frame.midY, listAddFrame.midY, accuracy: 1)
        }
        if phone {
            let open = app.buttons["Sidebar"]
            XCTAssertTrue(open.isHittable)
            if vertical {
                let search = app.buttons["Search"].firstMatch
                XCTAssertGreaterThan(open.frame.minY, 80)
                XCTAssertLessThan(open.frame.maxY, search.frame.minY)
                XCTAssertEqual(search.frame.midX, mark.frame.midX, accuracy: 2)
                capture("FoldedList")
            } else {
                XCTAssertLessThan(open.frame.midY, app.frame.height * 0.25)
            }
            XCTAssertEqual(open.frame.midX, mark.frame.midX, accuracy: 4)
        }
        app.buttons["Add"].tap()
        XCTAssertTrue(app.buttons["Web URL"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Video2Book Jobs"].exists)
        app.buttons["Web URL"].tap()
        XCTAssertTrue(app.textFields["Web URL"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        // At intermediate widths the list can be docked while Sources is hidden.
        let overlay = !phone && !segments["Library"].exists
        if phone { app.swipeRight() }
        else if overlay { app.buttons["Sidebar"].firstMatch.tap() }
        XCTAssertTrue(segments["Library"].waitForExistence(timeout: 5))
        let sidebarAdd = app.buttons[phone ? "Add" : "Add from Sidebar"]
        XCTAssertTrue(sidebarAdd.waitForExistence(timeout: 5))
        if phone {
            XCTAssertEqual(sidebarAdd.frame.midX, listAddFrame.midX, accuracy: 1)
            XCTAssertEqual(sidebarAdd.frame.midY, listAddFrame.midY, accuracy: 1)
            if vertical {
                XCTAssertEqual(app.buttons["Settings"].firstMatch.frame.midX, listAddFrame.midX, accuracy: 2)
                XCTAssertEqual(segments["Library"].firstMatch.frame.midX, listAddFrame.midX, accuracy: 3)
                capture("FoldedSidebar")
            }
        } else if overlay {
            XCTAssertLessThan(sidebarAdd.frame.maxX, app.frame.midX)
        } else {
            XCTAssertLessThan(sidebarAdd.frame.maxX, listAddFrame.minX)
        }
        sidebarAdd.tap()
        XCTAssertTrue(app.buttons["RSS Feed"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Import EPUB or PDF"].exists)
        app.buttons["RSS Feed"].tap()
        XCTAssertTrue(app.textFields["Feed URL"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        XCTAssertTrue(segments["Library"].waitForExistence(timeout: 5))
        segments["Library"].tap()
        XCTAssertTrue(sidebarAdd.isHittable)
        XCTAssertTrue(app.buttons["All Subscriptions"].waitForExistence(timeout: 5))
        app.buttons["All Subscriptions"].tap()
        XCTAssertTrue(segments["Covers"].waitForExistence(timeout: 5))
        segments["List"].tap()
        XCTAssertTrue(segments["List"].isSelected)
        if phone || overlay { app.buttons["Sidebar"].firstMatch.tap() }
        segments["Gallery"].tap()
        XCTAssertTrue(app.buttons["All Media"].waitForExistence(timeout: 5))
        app.buttons["Saved Media"].tap()
        XCTAssertTrue(app.buttons["Thumbnail Size"].waitForExistence(timeout: 5))
        XCTAssertFalse(mark.exists)
        XCTAssertTrue(app.buttons["Add"].isHittable)
        if vertical {
            XCTAssertLessThan(app.buttons["Thumbnail Size"].frame.maxY, app.buttons["Add"].frame.minY)
        } else {
            XCTAssertLessThan(app.buttons["Thumbnail Size"].frame.maxX, app.buttons["Add"].frame.minX)
        }
        app.buttons["Thumbnail Size"].tap()
        XCTAssertTrue(app.buttons["Small"].waitForExistence(timeout: 5))
        app.buttons["Small"].tap()
        app.buttons["Add"].tap()
        app.buttons["Video"].tap()
        XCTAssertTrue(app.textFields["Video URL"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        if phone { app.swipeRight() }
        else if overlay { app.buttons["Sidebar"].firstMatch.tap() }
        segments["Feeds"].tap()
        XCTAssertTrue(app.buttons["All Articles"].waitForExistence(timeout: 5))
        app.buttons["All Articles"].tap()
        XCTAssertTrue(segments["Starred"].waitForExistence(timeout: 5))
        selectUnread(in: app)
        XCTAssertTrue(segments["Unread"].isSelected)
    }

    func testSignOutReturnsToFreshLibraryWithoutRelaunch() {
        startOnPhoneDisplay()
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["EDDY_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["EDDY_TEST_READER"] = "1"
        app.launch()
        // Leave an article mounted under the settings sheet during sign-out.
        if app.frame.width < 1020 {
            let back = app.buttons["Back to list"].firstMatch
            XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 15))
            back.tap()
        }
        let add = app.buttons["Add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 15))
        let settings = app.buttons["Settings"].firstMatch
        if app.frame.width < 700 { app.swipeRight() }
        else if !settings.exists { app.buttons["Sidebar"].firstMatch.tap() }
        XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 5))
        settings.tap()
        let server = app.buttons["Servers & Libraries"].firstMatch
        if !server.waitForExistence(timeout: 2) || !server.isHittable { app.swipeUp() }
        server.tap()
        let erase = app.buttons["Sign Out and Erase Library…"].firstMatch
        XCTAssertTrue(erase.waitForExistence(timeout: 5))
        if !erase.isHittable { app.swipeUp() }
        erase.tap()
        let confirm = app.buttons["Sign Out and Erase"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(add.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertFalse(erase.exists)
        XCTAssertFalse(app.buttons["Try Again"].exists)
        XCTAssertTrue(app.buttons["Search"].firstMatch.isHittable)
        XCTAssertFalse(app.buttons["Reader.progress"].firstMatch.exists)
    }

    private func pastePairingLink(_ link: String, in app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["Camera Unavailable"].waitForExistence(timeout: 5))
        let paste = app.buttons["QRScanner.paste"]
        XCTAssertTrue(paste.wait(for: \.isHittable, toEqual: true, timeout: 5))
        paste.tap()
        let field = app.textFields["QRScanner.linkField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(link)
        let submit = app.buttons["QRScanner.submit"]
        XCTAssertTrue(submit.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        submit.tap()
    }

    func testQRScannerPasteAndConfirmServer() {
        let app = launchSettings()
        open("Servers & Libraries", in: app)
        let add = app.buttons["Servers.scanAdd"]
        let pair = app.buttons["Servers.scanPair"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertEqual(add.label, "Scan QR to Add Server")
        XCTAssertTrue(pair.waitForExistence(timeout: 5))
        XCTAssertEqual(pair.label, "Scan QR Code")
        pair.tap()
        pastePairingLink("eddy://pair?url=https%3A%2F%2Feddy.example.com&code=TEST", in: app)
        let confirmation = app.alerts["Pair with eddy.example.com?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        XCTAssertTrue(confirmation.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "https://eddy.example.com")).firstMatch.exists)
        XCTAssertTrue(confirmation.buttons["Pair This Library"].exists)
        XCTAssertTrue(confirmation.buttons["Add as New Library"].exists)
        confirmation.buttons["Cancel"].tap()
        XCTAssertTrue(pair.wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    #if compiler(>=6.4) && targetEnvironment(simulator)
    func testDuoUnfoldedQRScannerRetryThisLibrary() throws {
        guard #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge else {
            throw XCTSkip("Only on the Duo simulator")
        }
        let device = XCUIDevice.shared
        let angle = hinge.angle
        let orientation = device.orientation
        defer { hinge.angle = angle; device.orientation = orientation }
        let app = launchSettings()
        open("Servers & Libraries", in: app)
        app.buttons["Servers.scanAdd"].tap()
        XCTAssertTrue(app.buttons["QRScanner.paste"].waitForExistence(timeout: 5))
        hinge.angle = .pi
        device.orientation = .landscapeLeft
        pastePairingLink("eddy://pair?url=http%3A%2F%2F127.0.0.1%3A1&code=EXPIRED", in: app)
        let confirmation = app.alerts["Pair with 127.0.0.1:1?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["Pair This Library"].tap()
        let result = app.alerts["Server Pairing"]
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        result.buttons["OK"].tap()
        XCTAssertEqual(app.textFields["Server URL"].value as? String, "http://127.0.0.1:1")
    }
    #endif

    func testOpenPairingLinkOnLaunchAndRollback() throws {
        startOnPhoneDisplay()
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["EDDY_UI_TEST_ID"] = UUID().uuidString
        app.open(try XCTUnwrap(URL(string: "eddy://pair?url=http%3A%2F%2F127.0.0.1%3A1&code=EXPIRED")))
        let confirmation = app.alerts["Pair with 127.0.0.1:1?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 10))
        confirmation.buttons["Add as New Library"].tap()
        let result = app.alerts["Server Pairing"]
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        XCTAssertTrue(result.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Couldn’t pair")).firstMatch.exists)
        result.buttons["OK"].tap()
        XCTAssertTrue(app.buttons["Add"].waitForExistence(timeout: 5))
    }

    func testProfileSwitchFromSettingsAndSidebar() {
        startOnPhoneDisplay()
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["EDDY_UI_TEST_ID"] = UUID().uuidString
        app.launch()
        func sidebar() {
            XCTAssertTrue(app.buttons["Add"].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 10))
            if app.frame.width < 700 { app.swipeRight() }
            else if !app.buttons["Settings"].firstMatch.exists { app.buttons["Sidebar"].firstMatch.tap() }
            XCTAssertTrue(app.buttons["Settings"].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
        }
        sidebar()
        app.buttons["Settings"].firstMatch.tap()
        app.buttons["Servers & Libraries"].firstMatch.tap()
        app.buttons["Add Server / Library"].firstMatch.tap()
        sidebar()
        let menu = app.buttons["Switch Library"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        XCTAssertTrue((menu.value as? String)?.contains("New Library") == true)
        menu.tap()
        app.buttons["Default"].firstMatch.tap()
        sidebar()
        XCTAssertTrue((menu.value as? String)?.contains("Default") == true)
        app.buttons["Settings"].firstMatch.tap()
        app.buttons["Servers & Libraries"].firstMatch.tap()
        XCTAssertTrue(app.buttons["New Library"].firstMatch.waitForExistence(timeout: 5))
        capture("W2B-Servers")
        app.buttons["New Library"].firstMatch.press(forDuration: 0.7)
        app.buttons["Delete"].firstMatch.tap()
        app.buttons["Delete Library"].firstMatch.tap()
        XCTAssertTrue(app.buttons["New Library"].firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Default"].firstMatch.exists)
    }

    private func launchSettings() -> XCUIApplication {
        startOnPhoneDisplay()
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["EDDY_UI_TEST_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.buttons["Add"].waitForExistence(timeout: 15))
        let settings = app.buttons["Settings"].firstMatch
        if app.frame.width < 700 { app.swipeRight() }
        else if !settings.exists { app.buttons["Sidebar"].firstMatch.tap() }
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        if onDuo {
            XCTAssertGreaterThan(settings.frame.midX, app.frame.maxX - 64)
            XCTAssertGreaterThan(settings.frame.minY, app.buttons["Show list"].firstMatch.frame.maxY)
            XCTAssertEqual(settings.frame.midX, app.buttons["Add"].firstMatch.frame.midX, accuracy: 2)
        } else {
            XCTAssertLessThan(settings.frame.midX, app.frame.width * 0.2)
            XCTAssertGreaterThan(settings.frame.midY, app.frame.height * 0.75)
        }
        settings.tap()
        return app
    }

    private func open(_ name: String, in app: XCUIApplication) {
        let entry = app.buttons[name].firstMatch
        if !entry.waitForExistence(timeout: 2) || !entry.isHittable { app.swipeUp() }
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 5))
    }

    private func back(_ app: XCUIApplication) {
        // Duo moves the standard Back item into the vertical bar.
        let back = app.navigationBars.buttons.firstMatch
        if back.exists { back.tap() }
        else {
            app.buttons["Back"].firstMatch.tap()
        }
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    }

    func testReaderSettingsAndSeparateAIProviders() {
        let app = launchSettings()
        open("Full-Text Rules", in: app)
        app.buttons["Add Rule"].tap()
        XCTAssertTrue(app.navigationBars["Add Rule"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        back(app)
        open("Translation", in: app)
        XCTAssertTrue(app.switches["Enable Local Provider"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["API URL"].exists)
        capture("W2B-Translation-Off")
        app.swipeUp()
        XCTAssertEqual(app.switches["Daily Limit"].firstMatch.value as? String, "0")
        capture("W2B-Translation-Limit-Off")
        app.buttons["Add Rule"].tap()
        let minimum = app.textFields["Rule.minimum"]
        XCTAssertTrue(minimum.waitForExistence(timeout: 5))
        XCTAssertEqual(minimum.value as? String, "2000")
        app.switches["Foreign Only"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        app.buttons["Rule.save"].tap()
        XCTAssertTrue(minimum.waitForNonExistence(timeout: 5))
        back(app)
        open("Translation", in: app)
        let rule = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Foreign only'")).firstMatch
        XCTAssertTrue(rule.waitForExistence(timeout: 5))
        rule.tap()
        XCTAssertTrue(minimum.waitForExistence(timeout: 5))
        XCTAssertEqual(app.switches["Foreign Only"].firstMatch.value as? String, "1")
        app.buttons["Cancel"].tap()
        back(app)

        for role in ["Translation", "Summaries"] {
            open(role, in: app)
            let enable = app.switches["Enable Local Provider"].firstMatch
            if !enable.exists || !enable.isHittable || enable.frame.maxY > app.frame.maxY - 110 { app.swipeUp() }
            XCTAssertEqual(enable.value as? String, "0")
            enable.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
            XCTAssertEqual(enable.value as? String, "1")
            app.swipeUp()
            XCTAssertTrue(app.textFields["API URL"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.textFields["Model ID"].exists)
            XCTAssertTrue(app.secureTextFields["API Key"].exists)
            XCTAssertFalse(app.buttons["Test Provider"].isEnabled)
            if role == "Translation" { capture("W2B-Translation-On") }
            let limit = app.switches["Daily Limit"].firstMatch
            if !limit.exists || !limit.isHittable { app.swipeUp() }
            limit.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
            app.swipeUp()
            XCTAssertTrue(app.staticTexts["Used today: 0"].firstMatch.waitForExistence(timeout: 4))
            app.buttons["Save"].tap()
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        }
    }

    #if compiler(>=6.4) && targetEnvironment(simulator)
    func testDuoUnfoldedSettingsAndLanguageMenu() throws {
        guard #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge else {
            throw XCTSkip("Only on the Duo simulator")
        }
        let device = XCUIDevice.shared
        let angle = hinge.angle
        let orientation = device.orientation
        defer { hinge.angle = angle; device.orientation = orientation }
        let app = launchSettings()
        hinge.angle = .pi
        device.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["Servers & Libraries"].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 6))
        capture("W2B-Unfolded-Settings")
        open("Translation", in: app)
        XCTAssertEqual(app.switches["Daily Limit"].firstMatch.value as? String, "0")
        capture("W2B-Unfolded-Translation")
        let language = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Translate Into'")).firstMatch
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        language.tap()
        let other = app.buttons["Other…"].firstMatch
        XCTAssertTrue(other.waitForExistence(timeout: 5))
        capture("W2B-Languages")
        for option in ["简体中文", "繁體中文", "English", "日本語", "한국어", "Français", "Deutsch", "Español"] {
            XCTAssertTrue(app.buttons[option].firstMatch.exists)
        }
        other.tap()
        XCTAssertTrue(app.textFields["Custom language"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Save"].firstMatch.isEnabled)
    }
    #endif

    func testAppearanceTypographyAndAccounts() {
        let app = launchSettings()
        XCTAssertTrue(app.buttons["Servers & Libraries"].waitForExistence(timeout: 5))
        capture("W2B-Settings")
        XCTAssertFalse(app.buttons["Translation Rules"].exists)
        for (page, automatic) in [("App Appearance", "System"), ("Reader Appearance", "Auto")] {
            open(page, in: app)
            XCTAssertTrue(app.buttons[automatic].exists)
            XCTAssertTrue(app.buttons["Light"].exists)
            XCTAssertTrue(app.buttons["Dark"].exists)
            XCTAssertEqual(app.buttons["Comfort"].exists, page == "Reader Appearance")
            back(app)
        }
        open("Typography", in: app)
        XCTAssertTrue(app.staticTexts["Page Margin"].waitForExistence(timeout: 5))
        let presets = ["Compact", "Standard", "Wide", "Extra Wide"]
        let selected = presets.first { app.buttons[$0].firstMatch.isSelected } ?? "Standard"
        for preset in presets {
            let button = app.buttons[preset].firstMatch
            XCTAssertTrue(button.isHittable)
            button.tap()
            XCTAssertTrue(button.isSelected)
        }
        capture("W2B-Typography")
        app.buttons[selected].firstMatch.tap()
        XCTAssertTrue(app.sliders["Text size"].waitForExistence(timeout: 5))
        let family = app.buttons["Typography.chinese"]
        XCTAssertTrue(family.isHittable)
        let original = family.value as? String
        family.tap()
        XCTAssertTrue(app.buttons["LXGW WenKai"].waitForExistence(timeout: 5))
        app.buttons["Source Han Serif"].tap()
        XCTAssertEqual(family.value as? String, "Source Han Serif")
        if let original, original != "Source Han Serif" {
            family.tap()
            app.buttons[original].tap()
            XCTAssertEqual(family.value as? String, original)
        }
        back(app)

        open("Servers & Libraries", in: app)
        XCTAssertTrue(app.secureTextFields["Pairing Code"].waitForExistence(timeout: 5))
        back(app)
        open("FreshRSS", in: app)
        XCTAssertTrue(app.secureTextFields["API password"].waitForExistence(timeout: 5))
        back(app)
        app.swipeUp()
        XCTAssertTrue(app.buttons["Clear Cache"].waitForExistence(timeout: 4))
        capture("W2B-Storage")
        app.buttons["Close"].tap()
    }
}
