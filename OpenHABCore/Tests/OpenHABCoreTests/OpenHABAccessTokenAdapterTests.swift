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

struct OpenHABAccessTokenAdapterTests {
    let adapter = OpenHABAccessTokenAdapter(connectionConfiguration: ConnectionConfiguration(
        url: "https://home.example.com", username: "user", password: "secret", alwaysSendBasicAuth: true
    ))

    @Test(arguments: [
        ("https://home.example.com/icon/light", true),
        ("https://HOME.example.com/icon/light", true),
        ("https://api.iconify.design/mdi/lock.svg", false),
        ("https://home.example.com.evil.test/icon/light", false)
    ])
    func credentialsOnlyGoToTheServer(url: String, sendsCredentials: Bool) throws {
        let request = try adapter.adapt(URLRequest(url: #require(URL(string: url))))
        #expect((request.value(forHTTPHeaderField: "Authorization") != nil) == sendsCredentials)
    }
}
