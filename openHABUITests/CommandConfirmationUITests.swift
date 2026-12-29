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

/// Widgets with a `confirmCmd` ask before they send, the way BasicUI does. The fixture is
/// `UITestCommandConfirmationView`: its first line lists the commands that were sent.
@MainActor
final class CommandConfirmationUITests: XCTestCase {
    private var app: XCUIApplication!

    private var sent: String {
        app.staticTexts["UITestSentCommands"].label
    }

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        app.useEnglishLocale()
        app.launchEnvironment["UITest"] = "1"
        app.launchEnvironment["UITestCommandConfirmation"] = "1"
        app.launch()
        XCTAssertTrue(app.staticTexts["UITestSentCommands"].waitForExistence(timeout: 10))
    }

    override func tearDown() async throws {
        app = nil
        try await super.tearDown()
    }

    func testCancelledSwitchGoesBack() {
        let toggle = app.switches.firstMatch
        XCTAssertEqual(toggle.value as? String, "0")
        tapSwitch(toggle)
        answer("switch", with: "Cancel")
        waitUntil("the switch is off again") { toggle.value as? String == "0" }
        XCTAssertEqual(sent, "none")

        tapSwitch(toggle)
        answer("switch", with: "Confirm")
        waitForSent("switch=ON")
    }

    func testSetpointAsks() {
        let plus = app.buttons.matching(NSPredicate(format: "identifier == 'plus.circle' OR label == 'Add'")).firstMatch
        plus.tap()
        answer("setpoint", with: "Cancel")
        XCTAssertEqual(sent, "none")
        plus.tap()
        answer("setpoint", with: "Confirm")
        waitForSent("setpoint=21")
    }

    func testSliderAsksOnceOnReleaseAndGoesBack() {
        let slider = app.sliders.firstMatch
        let before = slider.normalizedSliderPosition
        slider.adjust(toNormalizedSliderPosition: 0.7)
        XCTAssertEqual(sent, "none", "Nothing may be sent while the thumb moves")
        answer("slider", with: "Cancel")
        waitUntil("the slider is back") { abs(slider.normalizedSliderPosition - before) < 0.05 }
        XCTAssertEqual(sent, "none")

        slider.adjust(toNormalizedSliderPosition: 0.7)
        answer("slider", with: "Confirm")
        waitUntil("the slider command is sent") { self.sent.hasPrefix("slider=") }
    }

    func testColorWheelOpensOnlyAfterConfirming() {
        app.buttons["Choose color"].tap()
        answer("color", with: "Cancel")
        XCTAssertFalse(app.buttons["Done"].exists)

        app.buttons["Choose color"].tap()
        answer("color", with: "Confirm")
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 4))
    }

    func testHoldingBrightnessIsATapWhenConfirming() {
        app.buttons["Increase brightness"].press(forDuration: 1)
        answer("color", with: "Confirm")
        waitForSent("color=ON")
    }

    func testStopDoesNotAsk() {
        let stop = app.buttons.matching(NSPredicate(format: "identifier == 'stop.circle' OR label CONTAINS[c] 'stop'")).firstMatch
        stop.tap()
        waitForSent("shutter=STOP")
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testTextInputAsksAfterItsOwnAlert() {
        app.buttons["Hello"].tap()
        XCTAssertTrue(app.buttons["Set value"].waitForExistence(timeout: 4))
        app.buttons["Set value"].tap()
        answer("text", with: "Confirm")
        waitForSent("text=Hello")
    }

    func testDateInputAsksAndGoesBack() {
        let picker = app.datePickers.firstMatch
        picker.tap()
        let day = app.buttons.matching(NSPredicate(format: "label CONTAINS 'March 20'")).firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 4))
        day.tap()
        answer("date", with: "Cancel")
        XCTAssertEqual(sent, "none")
        waitUntil("the date is back") {
            picker.descendants(matching: .any).allElementsBoundByIndex.contains { "\($0.label)\($0.value ?? "")".contains("10") }
        }
    }

    func testSegmentsAndGridButtonAsk() {
        app.buttons["Mode B"].tap()
        answer("segments", with: "Confirm")
        waitForSent("segments=B")

        app.buttons["button"].tap()
        answer("button", with: "Confirm")
        waitForSent("button=ON segments=B")
    }

    func testPressAndReleaseButtonsDoNothing() {
        app.staticTexts["Hold me"].press(forDuration: 0.6)
        let gridButton = app.buttons["holdbutton"]
        gridButton.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.6)
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 1))
        XCTAssertEqual(sent, "none")
    }

    // MARK: - Helpers

    private func tapSwitch(_ toggle: XCUIElement) {
        let inner = toggle.switches.firstMatch
        (inner.exists ? inner : toggle).tap()
    }

    private func answer(_ widget: String, with button: String) {
        let alert = app.alerts["Confirm"]
        XCTAssertTrue(alert.waitForExistence(timeout: 4), "Expected a question for \(widget)")
        XCTAssertTrue(alert.staticTexts["Really change \(widget)?"].exists)
        alert.buttons[button].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 4))
    }

    private func waitForSent(_ commands: String) {
        waitUntil("'\(commands)' is sent, got '\(sent)'") { self.sent == commands }
    }

    private func waitUntil(_ description: String, timeout: TimeInterval = 4, condition: @escaping () -> Bool) {
        let expectation = expectation(for: NSPredicate { _, _ in condition() }, evaluatedWith: nil)
        expectation.expectationDescription = description
        wait(for: [expectation], timeout: timeout)
    }
}
