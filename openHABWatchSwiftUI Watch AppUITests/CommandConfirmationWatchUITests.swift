// Copyright (c) 2010-2027 Contributors to the openHAB project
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

/// Widgets with a `confirmCmd` ask before they send. The fixture is `UITestCommandConfirmationView`.
@MainActor
final class CommandConfirmationWatchUITests: XCTestCase {
    private var app: XCUIApplication!

    private var sent: String {
        app.staticTexts["UITestSentCommands"].label
    }

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)"]
        app.launchEnvironment["UITestWatchDemo"] = "1"
        app.launchEnvironment["UITestCommandConfirmation"] = "1"
        app.launch()
        XCTAssertTrue(app.staticTexts["UITestSentCommands"].waitForExistence(timeout: 15))
    }

    override func tearDown() async throws {
        app = nil
        try await super.tearDown()
    }

    func testCancelledSwitchGoesBack() {
        let toggle = app.switches.firstMatch
        toggle.tap()
        answer("Cancel")
        let isOff = expectation(for: NSPredicate(format: "value == 'Off' OR value == '0'"), evaluatedWith: toggle)
        wait(for: [isOff], timeout: 4)
        XCTAssertEqual(sent, "none")

        toggle.tap()
        answer("Confirm")
        XCTAssertEqual(sent, "ON")
    }

    func testColorWheelAsksOnDone() {
        let color = app.buttons["Select color"]
        let done = app.buttons["Done"]
        scrollTo(color)
        color.tap()
        XCTAssertTrue(done.waitForExistence(timeout: 4), "The wheel opens without a question")
        done.tap()
        XCTAssertFalse(app.staticTexts["Really?"].waitForExistence(timeout: 1), "Nothing changed")
        XCTAssertTrue(color.waitForExistence(timeout: 4))

        for button in ["Cancel", "Confirm"] {
            color.tap()
            XCTAssertTrue(done.waitForExistence(timeout: 4))
            dragColorHandle()
            XCTAssertFalse(app.staticTexts["Really?"].waitForExistence(timeout: 1), "A new color must not ask before Done")
            done.tap()
            answer(button)
            XCTAssertTrue(app.staticTexts["UITestSentCommands"].waitForExistence(timeout: 4), "The wheel closes")
            if button == "Cancel" {
                XCTAssertEqual(sent, "none")
            }
        }
        XCTAssertEqual(sent.split(separator: " ").count, 1, "Got '\(sent)'")
        XCTAssertEqual(sent.split(separator: ",").count, 3, "Got '\(sent)'")
    }

    func testPushedSelectionAsksAndSends() {
        let mode = app.buttons.matching(NSPredicate(format: "label CONTAINS 'One'")).firstMatch
        scrollTo(mode)
        mode.tap()
        let two = app.buttons["Two"]
        XCTAssertTrue(two.waitForExistence(timeout: 4))
        tapEmptyPart(of: two)
        answer("Confirm")
        XCTAssertTrue(app.staticTexts["UITestSentCommands"].waitForExistence(timeout: 4), "The list closes")
        XCTAssertEqual(sent, "TWO")
    }

    /// Short labels leave most of the row and of each option empty.
    func testSelectionReactsToTapsBesideItsTexts() {
        let preset = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Preset'")).firstMatch
        scrollTo(preset)
        tapEmptyPart(of: preset)
        let optionB = app.buttons["B"]
        XCTAssertTrue(optionB.waitForExistence(timeout: 4), "The list opens")
        tapEmptyPart(of: optionB)
        answer("Confirm")
        XCTAssertTrue(app.staticTexts["UITestSentCommands"].waitForExistence(timeout: 4), "The list closes")
        XCTAssertEqual(sent, "B")
    }

    func testSetpointShowsOldAndNewValue() {
        let increase = app.buttons["Increase Heating"]
        scrollTo(increase)
        increase.tap()
        let message = "Really?\n20.0 °C → 20.5 °C"
        answer("Cancel", message: message)
        XCTAssertEqual(sent, "none")
        increase.tap()
        answer("Confirm", message: message)
        XCTAssertEqual(sent, "20.5 °C")
    }

    func testStopDoesNotAsk() {
        let stop = app.buttons["stop.circle.fill"]
        scrollTo(stop)
        stop.tap()
        XCTAssertFalse(app.staticTexts["Really?"].waitForExistence(timeout: 1))
        XCTAssertEqual(sent, "STOP")
    }

    /// Right of the label, and left of a value or checkmark at the end.
    private func tapEmptyPart(of element: XCUIElement) {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)).tap()
    }

    /// The handle is no element of its own; `colorHandle` marks it.
    private func dragColorHandle() {
        let handle = app.descendants(matching: .any)["colorHandle"]
        XCTAssertTrue(handle.waitForExistence(timeout: 4))
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: center)
    }

    private func scrollTo(_ element: XCUIElement) {
        for _ in 0 ..< 5 where !element.isHittable {
            app.swipeUp(velocity: .slow)
        }
    }

    private func answer(_ button: String, message: String = "Really?") {
        XCTAssertTrue(app.staticTexts[message].waitForExistence(timeout: 4), "Expected a question")
        app.buttons[button].firstMatch.tap()
        XCTAssertTrue(app.staticTexts[message].waitForNonExistence(timeout: 4))
    }
}
