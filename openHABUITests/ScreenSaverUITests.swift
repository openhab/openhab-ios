// Copyright (c) 2010-2026 Contributors to the openHAB project
//
// See the NOTICE file(s) distributed with this work for additional
// information.
//
// This program and the accompanying materials are made available under the
// terms of the Eclipse Public License 2.0 which is available at
// http://www.eclipse.org/legal/epl-2.0
//
// SPDX-License-Identifier: EPL-2.0

import XCTest

/// The screen saver's idle time, and the "Disable Idle Timeout" setting, while Main UI is showing.
@MainActor
final class ScreenSaverUITests: XCTestCase {
    private static let pageHTML = """
    <!DOCTYPE html><html>
    <head><meta name='viewport' content='width=device-width,initial-scale=1,viewport-fit=cover'></head>
    <body><button aria-label='UITest Screen Saver Page'>page</button><input type='text'></body></html>
    """

    private var app: XCUIApplication!

    private var clock: XCUIElement {
        app.staticTexts.matching(identifier: "ScreenSaverClock").firstMatch
    }

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["UITest"] = "1"
        app.launchEnvironment["UITestWebViewMode"] = "1"
        app.launchEnvironment["UITestInjectHTML"] = Data(Self.pageHTML.utf8).base64EncodedString()
    }

    override func tearDown() async throws {
        app = nil
        try await super.tearDown()
    }

    private func waitForPage() {
        let page = app.webViews.firstMatch.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "UITest Screen Saver Page")).firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 10), "The page should load")
    }

    /// Touching the page restarts the idle time, and the saver comes once the touches stop.
    func testSaverStaysAwayWhileThePageIsTouched() {
        app.launchEnvironment["UITestScreenSaverSeconds"] = "10"
        app.launch()
        waitForPage()

        let end = Date().addingTimeInterval(25)
        while Date() < end {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertFalse(clock.exists, "The saver should stay away while the page is touched")
        }

        XCTAssertTrue(clock.waitForExistence(timeout: 20), "The saver should appear once the touches stop")
    }

    /// Typing in the page counts, although the keyboard's touches do not reach the app.
    func testSaverStaysAwayWhileTypingInThePage() {
        app.launchEnvironment["UITestScreenSaverSeconds"] = "10"
        app.launch()
        waitForPage()
        let field = app.webViews.firstMatch.textFields.firstMatch
        field.tap()

        let end = Date().addingTimeInterval(25)
        while Date() < end {
            field.typeText("a")
            XCTAssertFalse(clock.exists, "The saver should stay away while typing")
        }
    }

    /// A tap on the clock counts as much as one on the background.
    func testTapOnTheClockDismissesTheSaver() {
        app.launchEnvironment["UITestScreenSaverSeconds"] = "5"
        app.launch()
        XCTAssertTrue(clock.waitForExistence(timeout: 20), "The saver should appear")

        clock.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        XCTAssertTrue(clock.waitForNonExistence(timeout: 3), "A tap on the clock should dismiss the saver")
    }

    /// VoiceOver and Switch Control need something to activate.
    func testSaverHasAnAccessibleDismissButton() {
        app.launchEnvironment["UITestScreenSaverSeconds"] = "5"
        app.launch()

        XCTAssertTrue(app.buttons["Dismiss Screen Saver"].waitForExistence(timeout: 20), "The saver should have a dismiss button")
    }

    /// The saver does not wait for a touch after the app was in the background.
    func testLeavingTheAppDismissesTheSaver() {
        app.launchEnvironment["UITestScreenSaverSeconds"] = "15"
        app.launch()
        XCTAssertTrue(clock.waitForExistence(timeout: 30), "The saver should appear")

        XCUIDevice.shared.press(.home)
        app.activate()

        XCTAssertTrue(clock.waitForNonExistence(timeout: 5), "Leaving the app should dismiss the saver")
    }

    /// The setting applies to Main UI, and still does after the app was in the background.
    func testIdleTimeoutIsDisabledInMainUI() {
        app.launchEnvironment["UITestIdleOff"] = "1"
        app.launch()
        waitForPage()
        waitForIdleTimer("disabled")

        XCUIDevice.shared.press(.home)
        app.activate()
        waitForIdleTimer("disabled")
    }

    private func waitForIdleTimer(_ state: String) {
        let reached = expectation(
            for: NSPredicate(format: "label == %@", state),
            evaluatedWith: app.staticTexts["UITestReport-idleTimer"]
        )
        wait(for: [reached], timeout: 10)
    }
}
