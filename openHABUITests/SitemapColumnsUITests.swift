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

/// The "Maximum Columns in Sitemaps" setting in App Settings. What the setting does to a sitemap's
/// layout is covered by `RowLayoutPolicyTests`: an iPhone in portrait has one column whatever it says.
@MainActor
final class SitemapColumnsUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        app.useEnglishLocale()
        app.launchEnvironment["UITest"] = "1"
        app.launchEnvironment["UITestOpenMenu"] = "1"
    }

    override func tearDown() async throws {
        app = nil
        try await super.tearDown()
    }

    /// App Settings offers one to three columns, shows where the count ends, and another count is a
    /// change to save.
    /// The test cancels, so the setting of the simulator stays as it was.
    func testAppSettingsOffersTheMaximumSitemapColumns() {
        app.launch()

        let appSettingsRow = app.buttons["App Settings"]
        XCTAssertTrue(appSettingsRow.waitForExistence(timeout: 5), "Menu should open via UITestOpenMenu")
        // The menu moves its rows down while its entries load: a tap before it has settled hits
        // whichever entry has taken the row's place.
        let sitemapsHeader = app.buttons.matching(NSPredicate(format: "label ==[c] 'Sitemaps'")).firstMatch
        XCTAssertTrue(sitemapsHeader.waitForExistence(timeout: 20), "Demo sitemaps should load into the open menu")
        var frame = appSettingsRow.frame
        for _ in 0 ..< 10 {
            usleep(500_000)
            let newFrame = appSettingsRow.frame
            if newFrame == frame {
                break
            }
            frame = newFrame
        }
        appSettingsRow.tap()
        XCTAssertTrue(app.navigationBars["App Settings"].waitForExistence(timeout: 5), "App Settings should open")

        let stepper = app.steppers["MaximumSitemapColumnsStepper"]
        XCTAssertTrue(stepper.waitForExistence(timeout: 5), "App Settings should offer the maximum sitemap columns")
        XCTAssertTrue(app.staticTexts["Maximum Columns in Sitemaps"].exists, "The stepper should say what it limits")
        let save = app.buttons["checkmark"]
        XCTAssertFalse(save.exists, "Nothing to save before a change")

        // Up to the limit: three columns, where the plus button shows that it goes no further.
        let increment = stepper.buttons["MaximumSitemapColumnsStepper-Increment"]
        let decrement = stepper.buttons["MaximumSitemapColumnsStepper-Decrement"]
        for _ in 0 ..< 3 where increment.isEnabled {
            increment.tap()
        }
        XCTAssertFalse(increment.isEnabled, "The plus button should be disabled at the limit")
        XCTAssertEqual(decrement.value as? String, "3", "The limit is three columns")
        let changedAtLimit = save.waitForExistence(timeout: 2)

        // Down to one column, the least there is.
        for _ in 0 ..< 3 where decrement.isEnabled {
            decrement.tap()
        }
        XCTAssertFalse(decrement.isEnabled, "The minus button should be disabled at one column")
        XCTAssertEqual(increment.value as? String, "1", "One column is the least")
        let changedAtOne = save.waitForExistence(timeout: 2)

        // Whatever the simulator is set to, one of the two ends is a change to save.
        XCTAssertTrue(changedAtLimit || changedAtOne, "Another column count is a change to save")
    }
}
