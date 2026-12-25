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

/// A sitemap page stops while it is off screen and loads again when it comes back. Runs in demo
/// mode (`UITest` = "1") against demo.openhab.org, looking things up by identifier.
@MainActor
final class SitemapNavigationUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["UITest"] = "1"
        app.launch()
    }

    override func tearDown() async throws {
        app = nil
        try await super.tearDown()
    }

    /// Leaving a linked page while it loads, and the root page beneath it, must leave both able
    /// to load again.
    func testLeavingAPageWhileItLoadsAndComingBack() {
        openSitemap("home")
        let kitchen = app.buttons["Kitchen"]
        XCTAssertTrue(kitchen.waitForExistence(timeout: 30), "The sitemap should list the Kitchen")

        // Back at once, while the Kitchen page is still loading.
        kitchen.tap()
        goBack()
        XCTAssertTrue(kitchen.waitForExistence(timeout: 15), "The root page should be shown again")
        XCTAssertTrue(kitchen.isHittable, "The root page should list the Kitchen again")

        kitchen.tap()
        XCTAssertTrue(app.sliders.firstMatch.waitForExistence(timeout: 15), "The Kitchen page should load again")

        goBack()
        XCTAssertTrue(kitchen.waitForExistence(timeout: 15), "The root page should be shown after the Kitchen page")
        kitchen.tap()
        XCTAssertTrue(app.sliders.firstMatch.waitForExistence(timeout: 15), "The Kitchen page should still load")
    }

    private func openSitemap(_ identifier: String) {
        let hamburger = app.buttons["HamburgerButton"]
        XCTAssertTrue(hamburger.waitForExistence(timeout: 30), "The app menu button should exist")
        hamburger.tap()
        let sitemap = app.buttons.matching(identifier: identifier).firstMatch
        XCTAssertTrue(sitemap.waitForExistence(timeout: 30), "The menu should list the sitemap \(identifier)")
        sitemap.tap()
    }

    private func goBack() {
        let back = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(back.waitForExistence(timeout: 10), "The linked page should have a back button")
        back.tap()
    }
}
