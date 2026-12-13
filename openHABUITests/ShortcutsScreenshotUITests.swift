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

import UIKit
import XCTest

/// Builds a "good night" shortcut in the Shortcuts app from openHAB actions and a message, and captures the editor.
/// It is a separate test from `OpenHABUITests.testShots`, because it drives another app. The screenshot is taken
/// as `11_Shortcut`, so `fastlane screenshots` picks it up like the others.
///
/// Shortcuts has no identifiers for most of its controls, and the action names are translated, so the lookups
/// accept the English and the German wording. Both are listed in `Wording`.
@MainActor
final class ShortcutsScreenshotUITests: XCTestCase {
    private enum Wording {
        static let switchState = ["Set Switch State", "Schalterzustand setzen"]
        static let itemState = ["Get Item State", "Item-Status erhalten"]
        static let sendMessage = ["Send Message", "Nachricht senden"]
        static let off = ["Off", "Aus"]
        static let messageText = ["Message", "Nachricht"]
        static let newShortcut = ["Add", "Hinzufügen", "New Shortcut", "Neuer Kurzbefehl"]
        static let editor = ["Editor"]
        static let continueButton = ["Continue", "Fortfahren"]
    }

    private var shortcuts: XCUIApplication!

    /// Synchronous, because waiting for an element in an async setUp blocks the main actor and XCTest stops the runner as a stalled wait.
    /// XCTest calls it on the main thread, so it may assume the isolation of the main actor.
    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false

        // The iPad and iPhone Duo simulators come without the Shortcuts app. Only the iPhone has it.
        let deviceName = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
        let isPad = MainActor.assumeIsolated { UIDevice.current.userInterfaceIdiom == .pad }
        try XCTSkipIf(isPad || deviceName.contains("Duo"), "The simulator \(deviceName) has no Shortcuts app")

        nonisolated(unsafe) let test = self
        MainActor.assumeIsolated {
            test.launchApps()
        }
    }

    private func launchApps() {
        // The item pickers of the actions list the items of the stored homes, which the openHAB app creates when it starts
        let openHAB = XCUIApplication()
        openHAB.launchEnvironment = ["UITest": "1"]
        setupSnapshot(openHAB)
        openHAB.launch()
        let started = openHAB.buttons["HamburgerButton"].waitForExistence(timeout: 60)
        XCTAssertTrue(started, "The openHAB app should start")

        shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        shortcuts.launch()
    }

    func testGoodNightShortcut() {
        dismissWelcomeScreens()
        openNewShortcutEditor()

        addAction(named: Wording.switchState)
        choose(Wording.off)
        // The picker of this action lists only the switch items
        chooseItem(named: "UtilityRoom_Light")

        addAction(named: Wording.itemState)
        chooseItem(named: "Bathroom_Window_Contact")

        addAction(named: Wording.sendMessage)

        settle(2)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "11_Shortcut"
        attachment.lifetime = .keepAlways
        add(attachment)
        snapshot("11_Shortcut")
    }

    // MARK: - Steps

    /// Shortcuts starts with a "what's new" page on the first launch
    private func dismissWelcomeScreens() {
        let proceed = button(Wording.continueButton)
        if proceed.waitForExistence(timeout: 10) {
            proceed.tap()
        }
    }

    /// The list of shortcuts has a plus button, which opens the "describe a shortcut" screen on devices with Apple Intelligence.
    /// The classic editor with the action picker is behind the "Editor" button of that screen.
    private func openNewShortcutEditor() {
        let plus = shortcuts.buttons.matching(NSPredicate(format: "label IN %@", Wording.newShortcut)).firstMatch
        let fallbackPlus = shortcuts.navigationBars.buttons.element(boundBy: shortcuts.navigationBars.buttons.count - 1)
        (plus.waitForExistence(timeout: 10) ? plus : fallbackPlus).tap()

        let editor = button(Wording.editor)
        XCTAssertTrue(editor.waitForExistence(timeout: 20), "The new shortcut should offer the editor")
        editor.tap()
        XCTAssertTrue(shortcuts.searchFields.firstMatch.waitForExistence(timeout: 20), "The action search should show in the editor")
    }

    /// Searches for the action of the openHAB app (or another app) and adds it to the shortcut
    private func addAction(named names: [String]) {
        let search = shortcuts.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), "The action search should exist")
        search.tap()
        // The actions of an app are found by the name of the app. For the message action the title of the action is enough.
        let german = Locale.current.language.languageCode?.identifier == "de"
        search.typeText(names == Wording.sendMessage ? (german ? "Nachricht senden" : "Send Message") : "openHAB")

        let action = shortcuts.cells.matching(NSPredicate(format: "label IN %@", names)).firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 20), "The action \(names) should be listed")
        action.tap()
        settle(1)
    }

    /// Chooses an entry of the menu that a parameter of an action opens
    private func choose(_ names: [String]) {
        let parameter = shortcuts.buttons.matching(identifier: "enum").firstMatch
        XCTAssertTrue(parameter.waitForExistence(timeout: 10), "The action should have a parameter to choose")
        parameter.tap()
        let entry = button(names)
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "The menu should offer \(names)")
        entry.tap()
    }

    /// Picks an openHAB item in the picker of an action by the item name that the picker shows below the label.
    /// The picker lists the items sorted by name. Scrolling is more reliable than its search, which sometimes shows nothing.
    private func chooseItem(named itemName: String) {
        let itemParameter = shortcuts.buttons.matching(identifier: "enum").allElementsBoundByIndex.last
        XCTAssertNotNil(itemParameter, "The action should have an item parameter")
        itemParameter?.tap()

        // The picker is a sheet over the editor. The rows show "<item name> • <home>" below the label.
        let entry = shortcuts.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "\(itemName) •")).firstMatch
        let anyItem = shortcuts.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", " • ")).firstMatch
        XCTAssertTrue(anyItem.waitForExistence(timeout: 60), "The item picker should list the items")

        let list = shortcuts.tables.element(boundBy: shortcuts.tables.count - 1)
        var scrolls = 0
        while !(entry.exists && entry.isHittable), scrolls < 25 {
            // A fast swipe scrolls past rows within one step, so the item could be skipped
            list.swipeUp(velocity: .slow)
            scrolls += 1
        }
        XCTAssertTrue(entry.exists, "The picker should list \(itemName)")
        entry.tap()
        settle(1)
    }

    // MARK: - Helpers

    private func button(_ names: [String]) -> XCUIElement {
        shortcuts.buttons.matching(NSPredicate(format: "label IN %@", names)).firstMatch
    }

    private func settle(_ seconds: TimeInterval) {
        let expectation = XCTestExpectation(description: "settle")
        expectation.isInverted = true
        XCTWaiter().wait(for: [expectation], timeout: seconds)
    }
}
