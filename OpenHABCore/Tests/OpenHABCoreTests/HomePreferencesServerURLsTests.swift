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

struct HomePreferencesServerURLsTests {
    @Test("A home's servers are its local and remote one")
    func localAndRemote() throws {
        var home = try makeHome()
        home.demomode = false
        home.localConnectionConfig.url = "http://192.168.2.10:8080"
        home.remoteConnectionConfig.url = "https://home.example"

        #expect(home.serverURLs == ["http://192.168.2.10:8080", "https://home.example"])
    }

    @Test("A home with its remote connection disabled has only its local server")
    func remoteDisabled() throws {
        var home = try makeHome()
        home.demomode = false
        home.localConnectionConfig.url = "http://192.168.2.10:8080"
        home.remoteConnectionConfig.url = "https://home.example"
        home.disableRemoteConnection = true

        #expect(home.serverURLs == ["http://192.168.2.10:8080"])
    }

    @Test("A demo home's server is the demo server")
    func demo() throws {
        let home = try makeHome()

        #expect(home.serverURLs == [ConnectionConfiguration.demo.url])
    }

    private func makeHome() throws -> HomePreferences {
        try JSONDecoder().decode(HomePreferences.self, from: Data(#"{"id":"\#(UUID().uuidString)"}"#.utf8))
    }
}
