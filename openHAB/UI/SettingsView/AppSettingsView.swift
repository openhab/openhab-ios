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
import os
import SwiftUI

struct AppSettingsView: View, SettingsSheetView {
    struct AppSettingsSnapshot: Equatable {
        var idleOff = true
        var sendCrashReports = false
        var hideStatusBar = false
        var hideNavigationBar = false
        var showSearchField = true
        var maximumSitemapColumns = ApplicationPreferences.sitemapColumnsLimit
    }

    @State var current = AppSettingsSnapshot()
    @State var initial = AppSettingsSnapshot()
    @State private var settingsSitemapDiagnosticsLogging = false
    @State private var viewAppearedOnce = false

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                Toggle("Disable Idle Timeout", isOn: $current.idleOff)
                NavigationLink("Screen Saver Settings") {
                    ScreenSaverSettingsView()
                }
            }

            Section(header: Text("User Interface")) {
                Toggle("Hide Status Bar", isOn: $current.hideStatusBar)
                Toggle("Show Search Field in Sitemaps", isOn: $current.showSearchField)
            }

            // Own section so the footer explanation visibly belongs to this stepper only
            Section(
                footer: Text("On wide screens, sitemaps arrange their entries in several columns. This limits how many columns they use.")
            ) {
                // The stepper disables its plus button at the limit, which shows that it ends there.
                Stepper(
                    value: $current.maximumSitemapColumns,
                    in: 1 ... ApplicationPreferences.sitemapColumnsLimit
                ) {
                    LabeledContent("Maximum Columns in Sitemaps") {
                        Text(current.maximumSitemapColumns, format: .number)
                    }
                }
                .accessibilityIdentifier("MaximumSitemapColumnsStepper")
            }

            // Own section so the footer explanation visibly belongs to this toggle only
            Section(
                footer: Text("Hides the navigation bar and the menu button. To show them for a few seconds, touch the screen with three fingers and hold. They stay shown while VoiceOver or Switch Control is on.")
            ) {
                Toggle("Hide Navigation Bar", isOn: $current.hideNavigationBar)
                    .accessibilityIdentifier("HideNavigationBarToggle")
            }

            Section(header: Text("Security")) {
                NavigationLink("Client Certificates") {
                    ClientCertificatesView()
                }
                NavigationLink("Accepted Server Certificates") {
                    ServerCertificatesView()
                }
            }

            DebugSettingsView(
                settingsSendCrashReports: $current.sendCrashReports,
                settingsSitemapDiagnosticsLogging: $settingsSitemapDiagnosticsLogging
            )

            AboutSettingsView()
        }
        .formStyle(.grouped)
        .navigationTitle("App Settings")
        .settingsSheet(from: self)
        .task {
            guard !viewAppearedOnce else { return }
            viewAppearedOnce = true
            current = await AppSettingsSnapshot(from: .shared)
            settingsSitemapDiagnosticsLogging = await (Preferences.shared.applicationPreferences).sitemapDiagnosticsLogging
            initial = current
        }
    }

    func onSave() {
        Task { @MainActor in
            await saveSettings()
            NotificationCenter.default.post(name: NSNotification.Name("org.openhab.preferences.saved"), object: nil)
            dismiss()
        }
    }

    func onRevert() {
        current = initial
    }

    func onCancel() {
        dismiss()
    }

    private func saveSettings() async {
        await Preferences.shared.setIdleOff(current.idleOff)
        if current.idleOff != initial.idleOff {
            await IdleTimerService.shared.applyChangedPreference()
        }
        await Preferences.shared.setSendCrashReports(current.sendCrashReports)
        await Preferences.shared.setHideStatusBar(current.hideStatusBar)
        await Preferences.shared.setHideNavigationBar(current.hideNavigationBar)
        HideNavigationBarSystemSetting.write(current.hideNavigationBar)
        let showSearchField = current.showSearchField
        let maximumSitemapColumns = current.maximumSitemapColumns
        let sitemapDiagnosticsLogging = settingsSitemapDiagnosticsLogging
        await Preferences.shared.modifyApplicationPreferences { prefs in
            prefs.showSearchField = showSearchField
            prefs.maximumSitemapColumns = maximumSitemapColumns
            prefs.sitemapDiagnosticsLogging = sitemapDiagnosticsLogging
        }
    }
}

extension AppSettingsView.AppSettingsSnapshot {
    /// Loads a snapshot from a `Preferences` instance.
    init(from preferences: Preferences) async {
        idleOff = await preferences.idleOff
        sendCrashReports = await preferences.sendCrashReports
        hideStatusBar = await preferences.hideStatusBar
        hideNavigationBar = await preferences.hideNavigationBar
        let applicationPreferences = await preferences.applicationPreferences
        showSearchField = applicationPreferences.showSearchField
        maximumSitemapColumns = applicationPreferences.maximumSitemapColumns
    }
}

#Preview {
    NavigationStack {
        AppSettingsView()
    }
}
