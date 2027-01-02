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

    func testEarlierCommandLeavesTheSwitchAloneDuringAQuestion() {
        app.terminate()
        app.launchEnvironment["UITestSwitchSucceedsDuringQuestion"] = "3"
        app.launch()
        let toggle = app.switches.firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        tapSwitch(toggle)
        answer("switch", with: "Confirm")
        waitForSent("switch=ON")
        tapSwitch(toggle)
        answer("switch", with: "Cancel")
        waitUntil("the switch is off again") { toggle.value as? String == "0" }

        tapSwitch(toggle)
        XCTAssertTrue(app.alerts["Confirm"].waitForExistence(timeout: 4))
        // The confirmed command succeeds now, and the switch drops a sent value 2 s after that.
        let wentBack = expectation(for: NSPredicate { _, _ in toggle.value as? String == "0" }, evaluatedWith: nil)
        wentBack.isInverted = true
        wait(for: [wentBack], timeout: 5)
        answer("switch", with: "Cancel")
    }

    func testSetpointAsks() {
        let plus = app.buttons.matching(NSPredicate(format: "identifier == 'plus.circle' OR label == 'Add'")).firstMatch
        plus.tap()
        answer("setpoint", with: "Cancel", detail: "20 °C → 21 °C")
        XCTAssertEqual(sent, "none")
        plus.tap()
        answer("setpoint", with: "Confirm", detail: "20 °C → 21 °C")
        waitForSent("setpoint=21 °C")
    }

    func testSliderAsksOnceOnReleaseAndGoesBack() {
        let slider = app.sliders.firstMatch
        let before = slider.normalizedSliderPosition
        drag(slider, to: 0.7)
        XCTAssertEqual(sent, "none", "Nothing may be sent while the thumb moves")
        XCTAssertTrue(app.alerts["Confirm"].waitForExistence(timeout: 4))
        let movedValue = (slider.value as? String ?? "").replacing("%", with: "")
        XCTAssertNotEqual(movedValue, "20", "The thumb must stay where it was moved")
        XCTAssertTrue(app.staticTexts[movedValue].waitForExistence(timeout: 2), "The text must show the thumb's value during the question")
        answer("slider", with: "Cancel")
        waitUntil("the slider is back") { abs(slider.normalizedSliderPosition - before) < 0.05 }
        XCTAssertTrue(app.staticTexts["20 %"].waitForExistence(timeout: 2))
        XCTAssertEqual(sent, "none")

        drag(slider, to: 0.7)
        XCTAssertTrue(app.alerts["Confirm"].waitForExistence(timeout: 4))
        let askedValue = (slider.value as? String ?? "").replacing("%", with: "")
        answer("slider", with: "Confirm")
        waitForSent("slider=\(askedValue)")
    }

    func testCancelledColorTemperatureGoesBack() {
        func shown() -> Int {
            // "4,000K": the text has a thousands separator.
            let text = app.staticTexts.matching(NSPredicate(format: "label MATCHES '[0-9,]+K'")).firstMatch
            XCTAssertTrue(text.waitForExistence(timeout: 2), app.debugDescription)
            return Int(text.label.filter(\.isNumber)) ?? 0
        }
        func dragThumb(from kelvin: Int, by offset: CGFloat) {
            // The track lies between the two indicators below the text. The thumb is no element.
            let warm = app.images.matching(NSPredicate(format: "identifier == 'sun.min.fill'")).firstMatch.frame
            let cool = app.images.matching(NSPredicate(format: "identifier == 'snowflake'")).firstMatch.frame
            let fraction = CGFloat(kelvin - 2000) / 4500
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
                dx: warm.maxX + 8 + (cool.minX - warm.maxX - 16) * fraction,
                dy: warm.midY
            ))
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: offset, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.3)
        }

        XCTAssertEqual(shown(), 4000)
        dragThumb(from: 4000, by: 80)
        XCTAssertTrue(app.alerts["Confirm"].waitForExistence(timeout: 4))
        XCTAssertGreaterThan(shown(), 4000)
        answer("temperature", with: "Cancel")
        waitUntil("the server's value is back, got \(shown())") { shown() == 4000 }
        XCTAssertEqual(sent, "none")

        dragThumb(from: 4000, by: 80)
        answer("temperature", with: "Confirm")
        let confirmed = shown()
        waitForSent("temperature=\(confirmed)")

        // The server has not reported the confirmed value, but it is the one before this drag.
        dragThumb(from: confirmed, by: -80)
        XCTAssertTrue(app.alerts["Confirm"].waitForExistence(timeout: 4))
        XCTAssertNotEqual(shown(), confirmed)
        answer("temperature", with: "Cancel")
        waitUntil("the confirmed value is back") { shown() == confirmed }
    }

    func testConfirmedSelectionStaysVisible() {
        func selected(_ label: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
        }
        func assertChoiceStaysDuringQuestion() {
            XCTAssertTrue(app.alerts["Confirm"].waitForExistence(timeout: 4))
            XCTAssertTrue(selected("Scene B").waitForExistence(timeout: 2), "The row must show the choice during the question")
            // Longer than the 1.5 s after which a row drops a sent value.
            XCTAssertFalse(selected("Scene A").waitForExistence(timeout: 2.5), "The old value must not come back during the question")
        }

        selected("Scene A").tap()
        XCTAssertTrue(app.buttons["Scene B"].waitForExistence(timeout: 4))
        app.buttons["Scene B"].tap()
        assertChoiceStaysDuringQuestion()
        answer("selection", with: "Cancel")
        XCTAssertTrue(selected("Scene A").waitForExistence(timeout: 4))
        XCTAssertEqual(sent, "none")

        selected("Scene A").tap()
        XCTAssertTrue(app.buttons["Scene B"].waitForExistence(timeout: 4))
        app.buttons["Scene B"].tap()
        assertChoiceStaysDuringQuestion()
        answer("selection", with: "Confirm")
        waitForSent("selection=B")
        XCTAssertTrue(selected("Scene B").waitForExistence(timeout: 4))
    }

    func testColorWheelAsksOnDone() {
        let color = app.buttons["Choose color"]
        let before = color.value as? String
        func pickColor() {
            color.tap()
            let wheel = app.descendants(matching: .any)["Color wheel"]
            XCTAssertTrue(wheel.waitForExistence(timeout: 4), "The wheel opens without a question")
            wheel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
            XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 1), "A new color must not ask before Done")
        }

        pickColor()
        app.buttons["Done"].tap()
        XCTAssertTrue(app.alerts["Confirm"].waitForExistence(timeout: 4))
        XCTAssertEqual(sent, "none", "Nothing may be sent before the answer")
        answer("color", with: "Cancel")
        waitUntil("the old color is back") { color.value as? String == before }
        XCTAssertEqual(sent, "none")

        pickColor()
        app.buttons["Done"].tap()
        answer("color", with: "Confirm")
        waitUntil("a color is sent, got '\(sent)'") { self.sent.hasPrefix("color=") }
        XCTAssertNotEqual(color.value as? String, before)
    }

    func testColorWheelDoesNotAskWithoutAChangeOrDone() {
        let color = app.buttons["Choose color"]
        let before = color.value as? String
        color.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 4))
        app.buttons["Done"].tap()
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2))

        color.tap()
        let wheel = app.descendants(matching: .any)["Color wheel"]
        XCTAssertTrue(wheel.waitForExistence(timeout: 4))
        wheel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        // Swiping the bar itself is too short to close the sheet.
        let bar = app.navigationBars["Color"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
        bar.press(forDuration: 0.1, thenDragTo: bottom, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(wheel.waitForNonExistence(timeout: 4))
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2))
        XCTAssertEqual(color.value as? String, before)
        XCTAssertEqual(sent, "none")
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

    /// Holds a little longer than `tap()`, whose 0.05 s touch the switch can miss while the
    /// simulator is still busy after the first launch.
    private func tapSwitch(_ toggle: XCUIElement) {
        let inner = toggle.switches.firstMatch
        (inner.exists ? inner : toggle).press(forDuration: 0.2)
    }

    private func answer(_ widget: String, with button: String, detail: String? = nil) {
        let message = ["Really change \(widget)?", detail].compactMap(\.self).joined(separator: "\n")
        let alert = app.alerts["Confirm"]
        XCTAssertTrue(alert.waitForExistence(timeout: 4), "Expected a question for \(widget)")
        XCTAssertTrue(alert.staticTexts[message].exists, alert.debugDescription)
        alert.buttons[button].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 4))
    }

    /// Slower than `adjust(toNormalizedSliderPosition:)`, whose flick can end before the slider
    /// reports a change.
    private func drag(_ slider: XCUIElement, to position: CGFloat) {
        let start = slider.coordinate(withNormalizedOffset: CGVector(dx: slider.normalizedSliderPosition, dy: 0.5))
        let end = slider.coordinate(withNormalizedOffset: CGVector(dx: position, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.5)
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
