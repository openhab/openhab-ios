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

@testable import openHAB
import Testing
import UIKit

/// The tests do not suspend, because the notifications reach the managers of all tests that are running.
@MainActor
struct ScreenSaverManagerTests {
    private let manager = ScreenSaverManager()
    private let window = UIWindow()

    private func startMonitoring() {
        manager.startMonitoring(window: window, configuration: ScreenSaverConfiguration(idleInterval: 600, isEnabled: true))
    }

    private func showSaver() {
        startMonitoring()
        manager.presentSaver(configuration: ScreenSaverConfiguration(isEnabled: true, enablesAutoDimming: false))
    }

    private func recognizers() -> [TouchActivityRecognizer] {
        window.gestureRecognizers?.compactMap { $0 as? TouchActivityRecognizer } ?? []
    }

    @Test("A touch in the window restarts the idle time")
    func touchRestartsIdleTime() throws {
        startMonitoring()
        let before = try #require(manager.idleTimer)

        try #require(recognizers().first).touchesBegan([], with: UIEvent())

        #expect(!before.isValid)
        #expect(manager.idleTimer?.isValid == true)
    }

    @Test("Typing restarts the idle time")
    func typingRestartsIdleTime() throws {
        startMonitoring()
        let before = try #require(manager.idleTimer)

        NotificationCenter.default.post(name: UITextField.textDidChangeNotification, object: nil)

        #expect(!before.isValid)
        #expect(manager.idleTimer?.isValid == true)
    }

    @Test("Monitoring the same window again does not add another recognizer")
    func recognizerIsAddedOnce() {
        startMonitoring()
        startMonitoring()

        #expect(recognizers().count == 1)
    }

    @Test("A window that appears later is watched too")
    func laterWindowIsWatched() {
        NotificationCenter.default.post(name: UIWindow.didBecomeVisibleNotification, object: window)

        #expect(recognizers().count == 1)
    }

    @Test("Touches are only watched while the saver is turned on")
    func recognizerFollowsSetting() throws {
        manager.startMonitoring(window: window, configuration: ScreenSaverConfiguration(isEnabled: false))
        let recognizer = try #require(recognizers().first)
        #expect(!recognizer.isEnabled)

        manager.updateConfiguration(ScreenSaverConfiguration(idleInterval: 600, isEnabled: true))
        #expect(recognizer.isEnabled)

        manager.updateConfiguration(ScreenSaverConfiguration(isEnabled: false))
        #expect(!recognizer.isEnabled)
    }

    @Test("The main window is the rearmost normal one")
    func mainWindow() {
        let video = UIWindow()
        let saver = UIWindow()
        saver.windowLevel = .alert + 1

        #expect(ScreenSaverManager.mainWindow(among: [window, video, saver]) === window)
        #expect(ScreenSaverManager.mainWindow(among: [saver]) == nil)
    }

    @Test("The disable command holds through touches and the settings being applied again, until activate")
    func disableCommandHolds() {
        startMonitoring()

        NotificationCenter.default.post(name: .disableScreenSaver, object: nil)
        manager.noteUserActivity()
        startMonitoring()
        #expect(manager.idleTimer?.isValid == false)

        // Turned off so that `activate` does not show the saver over the test app.
        manager.updateConfiguration(ScreenSaverConfiguration(isEnabled: false))
        NotificationCenter.default.post(name: .activateScreenSaver, object: nil)
        startMonitoring()
        #expect(manager.idleTimer?.isValid == true)
    }

    @Test("The activate command keeps a saver that is already showing")
    func activateKeepsShownSaver() throws {
        showSaver()
        defer { manager.suspend() }
        let shown = try #require(manager.overlayWindow)

        NotificationCenter.default.post(name: .activateScreenSaver, object: nil)

        #expect(manager.overlayWindow === shown)
    }

    @Test("The activate command shows a new saver while the old one fades out")
    func activateDuringFadeOut() throws {
        showSaver()
        defer { manager.suspend() }
        let old = try #require(manager.overlayWindow)

        NotificationCenter.default.post(name: .disableScreenSaver, object: nil)
        #expect(manager.overlayWindow == nil)
        NotificationCenter.default.post(name: .activateScreenSaver, object: nil)
        let new = try #require(manager.overlayWindow)
        #expect(new !== old)
    }

    @Test("Leaving the foreground does not disable the saver")
    func suspendIsTemporary() {
        startMonitoring()

        manager.suspend()
        #expect(manager.idleTimer?.isValid == false)

        startMonitoring()
        #expect(manager.idleTimer?.isValid == true)
    }
}
