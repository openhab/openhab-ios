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

import OpenHABCore
import os.log
import SwiftUI
import UIKit

private class ScreenSaverHostingViewController: UIViewController {
    override var prefersStatusBarHidden: Bool {
        true
    }

    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation {
        .fade
    }
}

@MainActor
final class ScreenSaverManager: NSObject {
    static let shared = ScreenSaverManager()

    private(set) var configuration = ScreenSaverConfiguration() {
        didSet {
            for recognizer in touchRecognizers.allObjects {
                recognizer.isEnabled = configuration.isEnabled
            }
        }
    }

    /// The recognizers in the app's windows. They only get touches while the saver is turned on.
    private let touchRecognizers = NSHashTable<TouchActivityRecognizer>.weakObjects()

    private(set) var idleTimer: Timer?

    /// Set by the `device:screensaver:disable` command, until `activate`.
    private var isDisabledByCommand = false

    private weak var window: UIWindow?

    private(set) var overlayWindow: UIWindow?

    private var previousBrightness: CGFloat?

    private var screen: UIScreen? {
        window?.windowScene?.screen
    }

    private var lastActivity: Date?

    /// Internal for tests; the app uses `shared`.
    override init() {
        super.init()
        // The keyboard is in a window of its own, so its touches are not seen by a recognizer in the app's.
        for name in [UITextField.textDidChangeNotification, UITextView.textDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(noteUserActivity), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidBecomeVisible), name: UIWindow.didBecomeVisibleNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleDisableNotification), name: .disableScreenSaver, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleWakeNotification), name: .wakeScreenSaver, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleActivateNotification), name: .activateScreenSaver, object: nil)
    }

    /// The rearmost normal window. Not the key window: that can be the saver's, or a video's in full screen.
    static func mainWindow(among windows: [UIWindow]) -> UIWindow? {
        windows.first { $0.windowLevel == .normal }
    }

    func startMonitoring(window: UIWindow, configuration: ScreenSaverConfiguration = ScreenSaverConfiguration()) {
        self.configuration = configuration
        self.window = window
        trackTouches(in: window)
        resetIdleTimer()
    }

    /// Convenience variant that finds the app's main window internally — callers
    /// outside the UIKit layer do not need to pass a UIWindow.
    func startMonitoring(configuration: ScreenSaverConfiguration = ScreenSaverConfiguration()) {
        guard let windows = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?
            .windows,
            let mainWindow = Self.mainWindow(among: windows) else { return }
        windows.forEach(trackTouches)
        startMonitoring(window: mainWindow, configuration: configuration)
    }

    /// The saver's own window already has a recognizer, which wakes it, see `showSaver()`.
    private func trackTouches(in window: UIWindow) {
        guard window.gestureRecognizers?.contains(where: { $0 is TouchActivityRecognizer }) != true else { return }
        let recognizer = TouchActivityRecognizer { [weak self] in self?.noteUserActivity() }
        recognizer.isEnabled = configuration.isEnabled
        touchRecognizers.add(recognizer)
        window.addGestureRecognizer(recognizer)
    }

    /// Dismisses the saver and stops the idle time until something restarts it.
    func suspend() {
        idleTimer?.invalidate()
        dismissSaverIfNeeded()
    }

    /// Fetches the current screensaver preferences in one actor hop and (re)starts monitoring.
    func applyCurrentPreferences() {
        Task {
            var configuration = await ScreenSaverConfiguration(Preferences.shared.screensaverPreferences())
            #if DEBUG
            if let seconds = ProcessInfo.processInfo.environment["UITestScreenSaverSeconds"].flatMap(Double.init) {
                configuration.isEnabled = true
                configuration.idleInterval = seconds
                configuration.enablesAutoDimming = false
            }
            #endif
            startMonitoring(configuration: configuration)
        }
    }

    func updateConfiguration(_ newConfiguration: ScreenSaverConfiguration) {
        configuration = newConfiguration
        if overlayWindow != nil {
            dismissSaverIfNeeded()
        }

        if configuration.isEnabled {
            resetIdleTimer()
        }
    }

    /// Restarts the idle time. Touches on the saver itself wake it instead, see `showSaver()`.
    @objc func noteUserActivity() {
        guard configuration.isEnabled, overlayWindow == nil else { return }

        // Throttle: continuous gestures fire many touches per second.
        if let last = lastActivity, Date().timeIntervalSince(last) < 1.0 {
            return
        }
        lastActivity = Date()
        resetIdleTimer()
    }

    private func resetIdleTimer() {
        idleTimer?.invalidate()
        guard !isDisabledByCommand else { return }

        idleTimer = Timer.scheduledTimer(
            withTimeInterval: configuration.idleInterval,
            repeats: false
        ) { [weak self] _ in
            // Not in a task, which could still show the saver after the timer is invalidated.
            MainActor.assumeIsolated {
                self?.showSaver()
            }
        }
    }

    private func showSaver() {
        guard configuration.isEnabled else { return }
        guard overlayWindow == nil, let baseWindow = window else { return }
        Logger.screenSaver.debug("Presenting screen saver (overlay window)")

        let overlay: UIWindow
        if let scene = baseWindow.windowScene {
            overlay = UIWindow(windowScene: scene)
            overlay.frame = scene.coordinateSpace.bounds
        } else {
            let fallbackScene = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first
            overlay = UIWindow(frame: fallbackScene?.screen.bounds ?? .zero)
        }
        overlay.windowLevel = .alert + 1 // ensure above status bar
        overlay.backgroundColor = .clear
        overlay.addGestureRecognizer(TouchActivityRecognizer {
            NotificationCenter.default.post(name: .wakeScreenSaver, object: nil)
        })

        let hostVC = ScreenSaverHostingViewController()
        hostVC.view.backgroundColor = .clear
        overlay.rootViewController = hostVC
        overlay.makeKeyAndVisible()

        hostVC.setNeedsStatusBarAppearanceUpdate()

        let swiftUIView = ScreenSaverView(configuration: configuration)
        let hostingController = UIHostingController(rootView: swiftUIView)
        hostingController.view.backgroundColor = .clear
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false

        hostVC.addChild(hostingController)
        hostVC.view.addSubview(hostingController.view)
        hostingController.didMove(toParent: hostVC)

        NSLayoutConstraint.activate([
            hostingController.view.leadingAnchor.constraint(equalTo: hostVC.view.leadingAnchor),
            hostingController.view.trailingAnchor.constraint(equalTo: hostVC.view.trailingAnchor),
            hostingController.view.topAnchor.constraint(equalTo: hostVC.view.topAnchor),
            hostingController.view.bottomAnchor.constraint(equalTo: hostVC.view.bottomAnchor)
        ])

        hostingController.view.alpha = 0
        UIView.animate(withDuration: 0.3) {
            hostingController.view.alpha = 1.0
        }

        overlayWindow = overlay
        applyDimming()
    }

    private func dismissSaverIfNeeded() {
        // Released before the fade, so that a new saver can be shown during it.
        guard let overlay = overlayWindow.take() else { return }
        Logger.screenSaver.debug("Dismissing screen saver")
        if configuration.enablesAutoDimming {
            if configuration.restoresBrightness {
                restoreBrightnessIfNeeded()
            } else {
                let target = min(max(configuration.wakeBrightnessLevel, 0.0), 1.0)
                screen?.brightness = target
            }
        }
        UIView.animate(withDuration: 0.2) {
            overlay.alpha = 0
        } completion: { _ in
            overlay.isHidden = true
        }
    }

    private func applyDimming() {
        guard configuration.enablesAutoDimming else { return }
        previousBrightness = screen?.brightness
        var target = configuration.dimLevel
        target = min(max(target, 0.0), 1.0)
        screen?.brightness = target
    }

    private func restoreBrightnessIfNeeded() {
        guard let original = previousBrightness.take() else { return }
        screen?.brightness = original
    }

    /// This is used fo testing the screen saver in the Settings view (before settings are saved)
    @MainActor
    func presentSaver(configuration: ScreenSaverConfiguration) {
        self.configuration = configuration
        dismissSaverIfNeeded()
        showSaver()
    }

    @objc private func windowDidBecomeVisible(_ notification: Notification) {
        guard let window = notification.object as? UIWindow else { return }
        trackTouches(in: window)
    }

    @objc private func handleDisableNotification() {
        Logger.screenSaver.debug("Received disable screen saver notification")
        isDisabledByCommand = true
        suspend()
    }

    @objc private func handleWakeNotification() {
        Logger.screenSaver.debug("Received wake screen saver notification")
        resetIdleTimer()
        dismissSaverIfNeeded()
    }

    @objc private func handleActivateNotification() {
        Logger.screenSaver.debug("Received activate screen saver notification")
        isDisabledByCommand = false
        showSaver()
    }
}

/// Notifications that other parts of the app can send to control the screensaver
extension Notification.Name {
    static let disableScreenSaver = Notification.Name("disableScreenSaver")
    static let wakeScreenSaver = Notification.Name("wakeScreenSaver")
    static let activateScreenSaver = Notification.Name("activateScreenSaver")
}
