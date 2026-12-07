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

import Foundation
@testable import OpenHABCore
import Testing

struct PreferencesModifyActiveHomeIfStillTests {
    @Test("A change for a home that is no longer active is dropped")
    func dropsChangeForOtherHome() async {
        let before = await Preferences.shared.currentHomePreferences

        let changed = await Preferences.shared.modifyActiveHome(ifStill: UUID()) { home in
            home.defaultSitemap = "previous-home-sitemap"
        }

        #expect(!changed)
        #expect(await Preferences.shared.currentHomePreferences == before)
    }
}

struct HomePreferencesServerConnectionsTests {
    @Test("A home's connections are its local and remote one")
    func localAndRemote() throws {
        let home = try makeHome(local: "http://192.168.2.10:8080", account: "me@example.com")

        #expect(home.serverConnections == [home.localConnectionConfig.identity, home.remoteConnectionConfig.identity])
    }

    @Test("A home with its remote connection disabled has only its local connection")
    func remoteDisabled() throws {
        var home = try makeHome(local: "http://192.168.2.10:8080", account: "me@example.com")
        home.disableRemoteConnection = true

        #expect(home.serverConnections == [home.localConnectionConfig.identity])
    }

    @Test("A demo home's connection is the demo server's")
    func demo() throws {
        var home = try makeHome(local: "http://192.168.2.10:8080", account: "")
        home.demomode = true

        #expect(home.serverConnections == [ConnectionConfiguration.demo.identity])
    }

    @Test("Two homes on the same cloud URL with different accounts don't share a connection")
    func sharedCloudURL() throws {
        let home = try makeHome(local: "http://192.168.2.10:8080", account: "me@example.com")
        let holiday = try makeHome(local: "https://192.168.3.10:8443", account: "holiday@example.com")

        #expect(home.remoteConnectionConfig.url == holiday.remoteConnectionConfig.url)
        #expect(home.serverConnections.isDisjoint(with: holiday.serverConnections))
    }

    @Test("Settings that aren't server or account, e.g. the notification user id, don't change a connection")
    func notificationSettingsKeepConnection() throws {
        let home = try makeHome(local: "http://192.168.2.10:8080", account: "me@example.com")
        var registered = home
        registered.remoteConnectionConfig.cloudUserId = "cloud-user"
        registered.remoteConnectionConfig.supportsNotifications = true

        #expect(registered.serverConnections == home.serverConnections)
    }

    private func makeHome(local: String, account: String) throws -> HomePreferences {
        var home = try JSONDecoder().decode(HomePreferences.self, from: Data(#"{"id":"\#(UUID().uuidString)"}"#.utf8))
        home.demomode = false
        home.localConnectionConfig.url = local
        home.localConnectionConfig.username = account
        home.remoteConnectionConfig.url = "https://myopenhab.org"
        home.remoteConnectionConfig.username = account
        return home
    }
}
