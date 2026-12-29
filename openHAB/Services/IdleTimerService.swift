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

import OpenHABCore
import UIKit

/// Centralises UIApplication.isIdleTimerDisabled so callers outside the
/// UIKit layer do not need to import UIKit directly.
@MainActor
final class IdleTimerService {
    static let shared = IdleTimerService()

    var isDisabled: Bool {
        get { UIApplication.shared.isIdleTimerDisabled }
        set { UIApplication.shared.isIdleTimerDisabled = newValue }
    }

    /// What the `device:idletimer` command asked for. Wins over the setting until that is changed.
    private var commandedIsDisabled: Bool?

    private init() {}

    func applyCommand(isDisabled: Bool) {
        commandedIsDisabled = isDisabled
        self.isDisabled = isDisabled
    }

    /// The user changed the "Disable Idle Timeout" setting.
    func applyChangedPreference() async {
        commandedIsDisabled = nil
        await applyPreference()
    }

    /// Applies the "Disable Idle Timeout" setting, whatever the app is showing.
    func applyPreference(_ preferences: Preferences = .shared) async {
        #if DEBUG
        if let idleOff = ProcessInfo.processInfo.environment["UITestIdleOff"] {
            isDisabled = idleOff == "1"
            return
        }
        #endif
        let idleOff = await preferences.idleOff
        isDisabled = commandedIsDisabled ?? idleOff
    }
}
