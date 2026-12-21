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

    /// The shots of the launch argument -screenshotShots, which the lane retake_screenshots sets, or nil for all shots
    private var requestedShots: Set<String>? {
        guard let index = app.launchArguments.firstIndex(of: "-screenshotShots"), index + 1 < app.launchArguments.count else {
            return nil
        }
        return Set(app.launchArguments[index + 1].split(separator: ",").map(String.init))
    }

    /// The iPad and the unfolded iPhone Duo have the wide layout of a tablet. The Duo still reports the idiom of an iPhone,
    /// so the width of the window decides. The closed Duo and the other iPhones are narrower than this.
    private var isTabletLayout: Bool {
        app.windows.firstMatch.frame.width >= 600
    }

    private var homeTab: XCUIElement {
        app.links.matching(NSPredicate(format: "label BEGINSWITH %@", "house_fill")).firstMatch
    }

    /// The display that shows the app. XCUIScreen.main is the cover display of the iPhone Duo, which is off when it is unfolded,
    /// so the screen is the one with the size of the app window.
    private var appScreen: XCUIScreen {
        let window = app.windows.firstMatch.frame.size
        return XCUIScreen.screens.first { screen in
            let size = screen.screenshot().image.size
            return abs(size.width - window.width) < 1 && abs(size.height - window.height) < 1
        } ?? XCUIScreen.main
    }

    /// Synchronous, because the launch and the waits in an async setUp block the main actor and XCTest stops the runner as a stalled wait.
    /// XCTest calls it on the main thread, so it may assume the isolation of the main actor.
    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
        nonisolated(unsafe) let test = self
        MainActor.assumeIsolated {
            test.launchApp()
        }
    }

    override func tearDownWithError() throws {
        nonisolated(unsafe) let test = self
        MainActor.assumeIsolated {
            test.app = nil
        }
        try super.tearDownWithError()
    }

    private func launchApp() {
        app = XCUIApplication()
        app.launchEnvironment = ["UITest": "1"]
        setupSnapshot(app)
        app.launch()

        // The lane duo_open_screenshots unfolds the iPhone Duo after snapshot has restarted it, which can be after the launch.
        // setupSnapshot reads the arguments of the last snapshot run from a cache file, also in Xcode, so the argument
        // only counts on the iPhone Duo.
        let deviceName = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
        if app.launchArguments.contains("-screenshotUnfolded"), deviceName.contains("Duo") {
            let deadline = Date().addingTimeInterval(60)
            while !isTabletLayout, Date() < deadline {
                settle(1)
            }
            let unfolded = isTabletLayout
            XCTAssertTrue(unfolded, "The iPhone Duo should be unfolded, see the lane duo_open_screenshots")
        }
    }

    /// Takes every shot, or only those of the lane retake_screenshots. A step runs only if one of its shots is taken.
    func testShots() {
        if takes("04_Kitchen") {
            openSitemap("home")
            let kitchen = app.buttons["Kitchen"]
            XCTAssertTrue(kitchen.waitForExistence(timeout: 30), "The Smart Home sitemap should list the Kitchen")
            kitchen.tap()
            XCTAssertTrue(app.sliders.firstMatch.waitForExistence(timeout: 15), "The Kitchen page should show its controls")
            shoot("04_Kitchen")
        }

        if takes("09_Menu", "02_Locations", "03_LivingRoom") {
            openMainUIPage("Home")
        }

        if takes("09_Menu") {
            // The app menu with the Main UI pages, over the overview
            openMenu()
            expandMainUISectionIfNeeded()
            shoot("09_Menu")
            app.buttons["Home"].tap()
            _ = mainUITab(icon: "house_fill")
        }

        if takes("02_Locations", "03_LivingRoom") {
            mainUITab(icon: "placemark_fill").tap()
            let livingRoom = app.staticTexts["Living Room"].firstMatch
            XCTAssertTrue(livingRoom.waitForExistence(timeout: 15), "The Locations page should list the Living Room")
            settle(2)
            shoot("02_Locations")

            if takes("03_LivingRoom") {
                livingRoom.tap()
                settle(3)
                shoot("03_LivingRoom")
                let closeButtons = app.links.matching(NSPredicate(format: "label == 'multiply_circle_fill'"))
                closeButtons.element(boundBy: closeButtons.count - 1).tap()
                settle(1)
            }
        }

        if takes("06_Floorplan") {
            openMainUIPage("Floorplan")
            settle(5)
            shoot("06_Floorplan")
        }

        if takes("07_Charts") {
            openMainUIPage("Charts")
            showPreviousPeriod()
            // The charts draw their curves after the data has loaded
            settle(3)
            shoot("07_Charts")
        }

        // The energy page is only a shot on the phone layout
        if !isTabletLayout, takes("08_Energy") {
            openMainUIPage("EMS")
            settle(5)
            shoot("08_Energy")
        }

        if takes("10_Positions") {
            openMainUIPage("Positions")
            // The map tiles come from OpenStreetMap
            settle(10)
            shoot("10_Positions")
        }
    }

    private func takes(_ names: String...) -> Bool {
        guard let requestedShots else { return true }
        return names.contains { requestedShots.contains($0) }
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
        // so the page needs a second tap.
        for attempt in 1 ... 2 {
            openMenu()
            expandMainUISectionIfNeeded()
            let page = app.buttons[identifier]
            XCTAssertTrue(page.waitForExistence(timeout: 15), "The menu should list the Main UI page \(identifier)")
            page.tap()

            // The home page is the one with the tab bar. The web navigation bar of the other pages shows their title,
            // but the home page can have the same text in a link to the page, so its tab bar has to be gone as well.
            let shown = isHome
                ? homeTab.waitForExistence(timeout: 10)
                : app.staticTexts[identifier].waitForExistence(timeout: 30) && homeTab.waitForNonExistence(timeout: 5)
            if shown {
                break
            }
            XCTAssertLessThan(attempt, 2, "The page \(identifier) should be shown")
        }
        settle(3)
    }

    /// The chart page shows the current day only up to now, so it goes back to the previous day, which has the data of 24 hours.
    /// The period between the arrows is a date in the language of the shot, so the wait is for its text to change.
    private func showPreviousPeriod() {
        let previous = app.staticTexts["chevron_left"]
        XCTAssertTrue(previous.waitForExistence(timeout: 30), "The chart page should have an arrow to the previous period")
        let period = periodText(nextTo: previous)
        previous.tap()
        if let period {
            XCTAssertTrue(app.staticTexts[period].waitForNonExistence(timeout: 15), "The chart page should leave the period \(period)")
        }
    }

    /// The text in the row of the arrow. It is read from one snapshot of the app, because the elements of a query
    /// are resolved one by one and the chart page changes them while it draws.
    private func periodText(nextTo arrow: XCUIElement) -> String? {
        guard let tree = try? app.snapshot() else { return nil }
        let row = arrow.frame.midY
        var pending: [any XCUIElementSnapshot] = [tree]
        while let element = pending.popLast() {
            if element.elementType == .staticText, abs(element.frame.midY - row) < 10,
               !["chevron_left", "chevron_right"].contains(element.label) {
                return element.label
            }
            pending += element.children
        }
        return nil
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
        guard takes(name) else { return }
        settle(1)
        let screen = appScreen
        snapshot(name, screenshotProvider: screen)

        // Fastlane stores the shot. Attaching it as well lets the result bundle show it without fastlane.
        let attachment = XCTAttachment(screenshot: screen.screenshot())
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
