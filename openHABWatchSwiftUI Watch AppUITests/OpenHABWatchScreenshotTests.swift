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

/// Captures the Apple Watch App Store screenshots. Run it through `fastlane watch_screenshots`,
/// which exports the attached screenshots.
///
/// The app shows the "watch" sitemap of demo.openhab.org (`UITestWatchDemo` = "1" is read in `AppSettings`).
/// The numbered names set the order in the App Store.
@MainActor
final class OpenHABWatchScreenshotTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment = ["UITestWatchDemo": "1"]
        app.launch()
    }

    func testShots() {
        // The first row of the sitemap. Its label comes from the server, so it is the same in every language.
        XCTAssertTrue(app.staticTexts["Outside"].waitForExistence(timeout: 90), "The watch sitemap should show the status of the home")
        settle(3)
        shoot("01_Status")

        // The turns of the Digital Crown scroll the page by about a screen per 0.6
        scroll(by: 0.6)
        shoot("02_Lights")

        scroll(by: 0.6)
        shoot("03_Shutters")

        scroll(by: 1.6)
        shoot("04_Security")
    }

    private func scroll(by turns: CGFloat) {
        XCUIDevice.shared.rotateDigitalCrown(delta: turns)
        settle(1)
    }

    private func shoot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func settle(_ seconds: TimeInterval) {
        let expectation = XCTestExpectation(description: "settle")
        expectation.isInverted = true
        XCTWaiter().wait(for: [expectation], timeout: seconds)
    }
}
