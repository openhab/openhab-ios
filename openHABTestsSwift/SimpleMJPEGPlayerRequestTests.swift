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
@testable import openHAB
import OpenHABCore
import Testing

@MainActor
@Suite("The request for an MJPEG stream")
struct SimpleMJPEGPlayerRequestTests {
    private let basic = basicAuthHeader(username: "ann", password: "secret")

    private func authorization(for url: String,
                               username: String = "ann",
                               password: String = "secret",
                               alwaysSend: Bool = true) throws -> String? {
        let configuration = ConnectionConfiguration(
            url: "http://192.168.2.10:8080",
            username: username,
            password: password,
            alwaysSendBasicAuth: alwaysSend
        )
        let request = try SimpleMJPEGPlayer.request(for: #require(URL(string: url)), configuration: configuration)
        #expect(request.value(forHTTPHeaderField: "Accept") == "multipart/x-mixed-replace")
        return request.value(forHTTPHeaderField: "Authorization")
    }

    @Test("Carries username and password to the host of the connection, if the user chose so")
    func ownHost() throws {
        #expect(try authorization(for: "http://192.168.2.10:8080/proxy?sitemap=home&widgetId=0002") == basic)
        #expect(try authorization(for: "http://192.168.2.10:8080/proxy?sitemap=home&widgetId=0002", alwaysSend: false) == nil)
    }

    @Test("Carries none to another host")
    func otherHost() throws {
        #expect(try authorization(for: "http://192.168.2.20/stream.mjpeg") == nil)
    }

    @Test("Never carries an API token")
    func apiToken() throws {
        #expect(try authorization(for: "http://192.168.2.10:8080/proxy?sitemap=home&widgetId=0002", username: "oh.phone.abc", password: "") == nil)
    }
}
