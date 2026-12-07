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
import OpenHABCore
@testable import openHABWatch
import Testing

/// The watch restarts its network and page when the active home or its connections change. Two
/// homes can share their server URLs with different accounts, which the URLs alone don't show.
struct HomeConnectionsTests {
    @Test("A switch to a home on the same URLs with another account is a change")
    func sameURLsOtherAccount() throws {
        let myHome = try home(account: "me@example.com")
        let holiday = try home(account: "holiday@example.com")

        let before = HomeConnections(home: myHome, local: myHome.localConnectionConfig, remote: myHome.remoteConnectionConfig)
        let after = HomeConnections(home: holiday, local: holiday.localConnectionConfig, remote: holiday.remoteConnectionConfig)

        #expect(before.local?.url == after.local?.url)
        #expect(before.remote?.url == after.remote?.url)
        #expect(before != after)
    }

    @Test("Edited credentials of the same home are a change")
    func editedCredentials() throws {
        let id = UUID()
        let before = try home(id: id, account: "old@example.com")
        let after = try home(id: id, account: "new@example.com")

        #expect(HomeConnections(home: before, local: nil, remote: nil) != HomeConnections(home: after, local: nil, remote: nil))
    }

    @Test("The same home with the same connections is no change")
    func unchanged() throws {
        let myHome = try home(account: "me@example.com")

        #expect(HomeConnections(home: myHome, local: nil, remote: nil) == HomeConnections(home: myHome, local: nil, remote: nil))
    }

    private func home(id: UUID = UUID(), account: String) throws -> HomePreferences {
        var home = try JSONDecoder().decode(HomePreferences.self, from: Data(#"{"id":"\#(id.uuidString)"}"#.utf8))
        home.demomode = false
        home.localConnectionConfig.url = "http://192.168.2.10:8080"
        home.localConnectionConfig.username = account
        home.remoteConnectionConfig.url = "https://myopenhab.org"
        home.remoteConnectionConfig.username = account
        return home
    }
}
