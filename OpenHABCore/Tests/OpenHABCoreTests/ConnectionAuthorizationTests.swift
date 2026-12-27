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
import HTTPTypes
@testable import OpenHABCore
import Testing

@Suite("Credentials sent without being asked")
struct ConnectionAuthorizationTests {
    private let basic = basicAuthHeader(username: "ann", password: "secret")

    private func configuration(url: String = "http://192.168.2.10:8080",
                               username: String = "ann",
                               password: String = "secret",
                               alwaysSend: Bool = false,
                               isCloud: Bool = false) -> ConnectionConfiguration {
        ConnectionConfiguration(
            url: url,
            username: username,
            password: password,
            alwaysSendBasicAuth: alwaysSend,
            supportsNotifications: isCloud
        )
    }

    /// Sending them to an openHAB that does not allow Basic authentication, the default, cost the
    /// user the pages of the menu (issue 1412).
    @Test("Username and password only go to a cloud, or if the user chose so")
    func usernameAndPassword() {
        #expect(configuration().preemptiveAuthorizationHeader == nil)
        #expect(configuration(alwaysSend: true).preemptiveAuthorizationHeader == basic)
        #expect(configuration(isCloud: true).preemptiveAuthorizationHeader == basic)
        #expect(configuration(password: "", alwaysSend: true).preemptiveAuthorizationHeader == nil)
        #expect(configuration(username: "", password: "", alwaysSend: true).preemptiveAuthorizationHeader == nil)
    }

    /// A token in place of the username is what helped in issue 1411.
    @Test("An API token as the username goes to openHAB, but not to a cloud")
    func apiToken() {
        let token = basicAuthHeader(username: "oh.phone.abc", password: "")
        #expect(configuration(username: "oh.phone.abc", password: "").preemptiveAuthorizationHeader == token)
        #expect(configuration(username: "oh.phone.abc", password: "", isCloud: true).preemptiveAuthorizationHeader == nil)
        // With a password it is a username like any other.
        #expect(configuration(username: "oh.phone.abc").preemptiveAuthorizationHeader == nil)
    }

    /// The image proxy of openHAB hands the header on to the camera, in place of the camera's own
    /// credentials.
    @Test("An API token does not go with images and videos, not even on the host of the connection", arguments: [
        "http://192.168.2.10:8080/icon/light",
        "http://192.168.2.10:8080/proxy?sitemap=home&widgetId=0001",
        "https://example.com/camera.jpg"
    ])
    func apiTokenWithImages(url: String) {
        let configuration = configuration(username: "oh.phone.abc", password: "")
        #expect(configuration.preemptiveAuthorizationHeader(for: URL(string: url)) == nil)
        // Not even if the user chose to always send the credentials.
        let alwaysSending = self.configuration(username: "oh.phone.abc", password: "", alwaysSend: true)
        #expect(alwaysSending.preemptiveAuthorizationHeader(for: URL(string: url)) == nil)
    }

    @Test("Another host does not get them", arguments: [
        ("http://192.168.2.10:8080/icon/light", true),
        ("https://192.168.2.10/video", true),
        ("http://192.168.2.11:8080/icon/light", false),
        ("https://example.com/camera.jpg", false)
    ])
    func otherHosts(url: String, isSent: Bool) {
        let header = configuration(alwaysSend: true).preemptiveAuthorizationHeader(for: URL(string: url))
        #expect(header == (isSent ? basic : nil))
    }

    @Test("A cloud also gets them on the hosts below its own", arguments: [
        ("https://myopenhab.org/api/v1/notifications", true),
        ("https://home.myopenhab.org/", true),
        ("https://notmyopenhab.org/", false),
        ("https://myopenhab.org.example.com/", false)
    ])
    func cloudHosts(url: String, isSent: Bool) {
        let header = configuration(url: "https://myopenhab.org", isCloud: true).preemptiveAuthorizationHeader(for: URL(string: url))
        #expect(header == (isSent ? basic : nil))
    }

    @Test("A request without a URL gets none")
    func noURL() {
        #expect(configuration(alwaysSend: true).preemptiveAuthorizationHeader(for: nil) == nil)
    }

    @Test("Requests to the REST API carry what the rule says")
    func restRequests() async throws {
        #expect(try await sentAuthorization(configuration()) == nil)
        #expect(try await sentAuthorization(configuration(alwaysSend: true)) == basic)
    }

    private func sentAuthorization(_ configuration: ConnectionConfiguration) async throws -> String? {
        let (response, _) = try await AuthorisationMiddleware(configuration: configuration).intercept(
            HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/items"),
            body: nil,
            baseURL: #require(URL(string: configuration.url)),
            operationID: "getItems"
        ) { request, _, _ in
            // The answer carries the header back.
            var response = HTTPResponse(status: .ok)
            response.headerFields[.authorization] = request.headerFields[.authorization]
            return (response, nil)
        }
        return response.headerFields[.authorization]
    }
}
