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

import os.log
import XCTest

/// Captures the App Store screenshots. Run it through `fastlane screenshots`.
///
/// The file names are numbered so that `deliver` uploads the shots in the order shown in the App Store.
/// The test captures every shot in whatever appearance the simulator has. The `screenshots` lane runs it
/// once light and once dark, then keeps the light or the dark version of each shot (see `Fastfile`).
///
/// The app runs in demo mode (`UITest` = "1") against demo.openhab.org. Everything is looked up by
/// accessibility identifier or by the icon name in a web view label, never by translated text,
/// so the same test produces the English and the German shots.
@MainActor
class OpenHABUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment = ["UITest": "1"]
        setupSnapshot(app)
        app.launch()
    }

    override func tearDown() async throws {
        app = nil
        try await super.tearDown()
    }

    func testShots() {
        openSitemap("home")
        let kitchen = app.buttons["Kitchen"]
        XCTAssertTrue(kitchen.waitForExistence(timeout: 30), "The Smart Home sitemap should list the Kitchen")
        kitchen.tap()
        XCTAssertTrue(app.sliders.firstMatch.waitForExistence(timeout: 15), "The Kitchen page should show its controls")
        shoot("04_Kitchen")

        openMainUIPage("Home")

        // The app menu with the Main UI pages, over the overview
        openMenu()
        expandMainUISectionIfNeeded()
        shoot("09_Menu")
        app.buttons["Home"].tap()
        _ = mainUITab(icon: "house_fill")

        mainUITab(icon: "placemark_fill").tap()
        let livingRoom = app.staticTexts["Living Room"].firstMatch
        XCTAssertTrue(livingRoom.waitForExistence(timeout: 15), "The Locations page should list the Living Room")
        settle(2)
        shoot("02_Locations")

        livingRoom.tap()
        settle(3)
        shoot("03_LivingRoom")
        let closeButtons = app.links.matching(NSPredicate(format: "label == 'multiply_circle_fill'"))
        closeButtons.element(boundBy: closeButtons.count - 1).tap()
        settle(1)

        openMainUIPage("Floorplan")
        settle(5)
        shoot("06_Floorplan")

        openMainUIPage("Charts")
        // The charts draw their curves after the page has loaded
        settle(7)
        shoot("07_Charts")

        // The energy page is only a shot on the phone layout
        if !isTabletLayout {
            openMainUIPage("EMS")
            settle(5)
            shoot("08_Energy")
        }

        openMainUIPage("Positions")
        // The map tiles come from OpenStreetMap
        settle(10)
        shoot("10_Positions")
    }

    /// The iPad and the unfolded iPhone Duo have the wide layout of a tablet. The Duo still reports the idiom of an iPhone,
    /// so the width of the window decides. The closed Duo and the other iPhones are narrower than this.
    private var isTabletLayout: Bool {
        app.windows.firstMatch.frame.width >= 600
    }

    // MARK: - Navigation

    private func openMenu() {
        let hamburger = app.buttons["HamburgerButton"]
        XCTAssertTrue(hamburger.waitForExistence(timeout: 30), "The app menu button should exist")
        hamburger.tap()
    }

    /// The menu lists the Main UI pages only once the section is expanded.
    private func expandMainUISectionIfNeeded() {
        let mainUI = app.buttons["Main UI"]
        XCTAssertTrue(mainUI.waitForExistence(timeout: 30), "The menu should offer the Main UI section")
        guard !app.buttons["Home"].exists else { return }
        mainUI.tap()
    }

    /// Opens a page of the Main UI from the app menu and waits until it is shown.
    private func openMainUIPage(_ identifier: String) {
        let isHome = identifier == "Home"
        // After a sitemap was open, the first tap only brings back the Main UI page that was open before,
        // so the home page needs a second tap.
        for attempt in 1 ... 2 {
            openMenu()
            expandMainUISectionIfNeeded()
            let page = app.buttons[identifier]
            XCTAssertTrue(page.waitForExistence(timeout: 15), "The menu should list the Main UI page \(identifier)")
            page.tap()

            // The home page is the one with the tab bar. The web navigation bar of the other pages shows their title.
            let shown = isHome ? homeTab.waitForExistence(timeout: 10) : app.staticTexts[identifier].waitForExistence(timeout: 30)
            if shown {
                break
            }
            XCTAssertLessThan(attempt, 2, "The page \(identifier) should be shown")
        }
        settle(3)
    }

    private var homeTab: XCUIElement {
        app.links.matching(NSPredicate(format: "label BEGINSWITH %@", "house_fill")).firstMatch
    }

    private func openSitemap(_ identifier: String) {
        openMenu()
        let sitemap = app.buttons.matching(identifier: identifier).firstMatch
        XCTAssertTrue(sitemap.waitForExistence(timeout: 30), "The menu should list the sitemap \(identifier)")
        sitemap.tap()
    }

    /// A tab of the Main UI home page. The label of a web link starts with its icon name, which does not depend on the language.
    private func mainUITab(icon: String) -> XCUIElement {
        let tab = app.links.matching(NSPredicate(format: "label BEGINSWITH %@", icon)).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 30), "The Main UI should have a tab with the icon \(icon)")
        return tab
    }

    // MARK: - Capturing

    private func shoot(_ name: String) {
        settle(1)
        snapshot(name)

        // Fastlane stores the shot. Attaching it as well lets the result bundle show it without fastlane.
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Lets web content, charts and map tiles finish rendering. There is nothing to wait for in the accessibility tree.
    private func settle(_ seconds: TimeInterval) {
        let expectation = XCTestExpectation(description: "settle")
        expectation.isInverted = true
        XCTWaiter().wait(for: [expectation], timeout: seconds)
    }
}

extension XCUIApplication {
    /// The tests look elements up by their English labels, so run the app in English
    /// whatever language the simulator uses.
    func useEnglishLocale() {
        launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    }
}
