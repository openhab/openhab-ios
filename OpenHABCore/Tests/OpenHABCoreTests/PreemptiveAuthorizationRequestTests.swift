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
import os
import Testing

/// Answers every request with 200 and the answer of a cloud to `api/v1/proxyurl`, and keeps the
/// headers the request came with. Tests tell their requests apart by the URL, so they can run in
/// parallel.
final class HeaderRecordingURLProtocol: URLProtocol {
    static let proxyURL = "https://home.cloud.test"

    private static let recorded = OSAllocatedUnfairLock<[URL: [String: String]]>(initialState: [:])

    static var sessionConfiguration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HeaderRecordingURLProtocol.self]
        return configuration
    }

    /// The headers of the request to `url`, nil if there was none.
    static func headers(sentTo url: URL) -> [String: String]? {
        recorded.withLock { $0[url] }
    }

    override static func canInit(with request: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let headers = request.allHTTPHeaderFields ?? [:]
        Self.recorded.withLock { $0[url] = headers }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"url":"\#(Self.proxyURL)"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// `ConnectionAuthorizationTests` tests the rule. These test that the places that send requests
/// apply it.
@Suite("The places that send requests apply the rule for credentials")
struct PreemptiveAuthorizationRequestTests {
    private let basic = basicAuthHeader(username: "ann", password: "secret")

    private func configuration(url: String = "http://openhab.test:8080",
                               username: String = "ann",
                               password: String = "secret",
                               alwaysSend: Bool = true,
                               isCloud: Bool = false) -> ConnectionConfiguration {
        ConnectionConfiguration(
            url: url,
            username: username,
            password: password,
            alwaysSendBasicAuth: alwaysSend,
            supportsNotifications: isCloud
        )
    }

    /// A URL no other test asks for.
    private func uniqueURL(_ base: String) throws -> URL {
        try #require(URL(string: "\(base)/\(UUID().uuidString)"))
    }

    // MARK: - HTTPClient

    private func authorizationSentByHTTPClient(_ configuration: ConnectionConfiguration, to url: URL) async throws -> String? {
        let client = HTTPClient(connectionConfiguration: configuration, sessionConfiguration: HeaderRecordingURLProtocol.sessionConfiguration)
        defer { client.session.finishTasksAndInvalidate() }
        let _: (Data, URLResponse) = try await client.doRequest(baseURL: url, type: .data)
        let headers = try #require(HeaderRecordingURLProtocol.headers(sentTo: url))
        return headers["Authorization"]
    }

    @Test("HTTPClient sends username and password to the host of the connection")
    func httpClientOwnHost() async throws {
        let url = try uniqueURL("http://openhab.test:8080/icon")
        #expect(try await authorizationSentByHTTPClient(configuration(), to: url) == basic)
    }

    @Test("HTTPClient sends none if the user did not choose so")
    func httpClientNotChosen() async throws {
        let url = try uniqueURL("http://openhab.test:8080/icon")
        #expect(try await authorizationSentByHTTPClient(configuration(alwaysSend: false), to: url) == nil)
    }

    @Test("HTTPClient sends none to another host")
    func httpClientOtherHost() async throws {
        let url = try uniqueURL("http://camera.test/image")
        #expect(try await authorizationSentByHTTPClient(configuration(), to: url) == nil)
    }

    @Test("HTTPClient does not send an API token")
    func httpClientAPIToken() async throws {
        let url = try uniqueURL("http://openhab.test:8080/proxy")
        let token = configuration(username: "oh.phone.abc", password: "")
        #expect(try await authorizationSentByHTTPClient(token, to: url) == nil)
    }

    // MARK: - OpenHABAccessTokenAdapter

    @Test("The adapter for images sends username and password only to the host of the connection")
    func imageAdapter() throws {
        let adapter = OpenHABAccessTokenAdapter(connectionConfiguration: configuration())
        let own = try URLRequest(url: #require(URL(string: "http://openhab.test:8080/icon/light")))
        let other = try URLRequest(url: #require(URL(string: "http://camera.test/image.jpg")))

        #expect(adapter.adapt(own).value(forHTTPHeaderField: "Authorization") == basic)
        #expect(adapter.modified(for: own)?.value(forHTTPHeaderField: "Authorization") == basic)
        #expect(adapter.adapt(other).value(forHTTPHeaderField: "Authorization") == nil)
        #expect(adapter.modified(for: other) == other)
    }

    @Test("The adapter for images sends none if the user did not choose so, and never an API token")
    func imageAdapterWithoutCredentials() throws {
        let own = try URLRequest(url: #require(URL(string: "http://openhab.test:8080/proxy?sitemap=home&widgetId=0001")))

        let notChosen = OpenHABAccessTokenAdapter(connectionConfiguration: configuration(alwaysSend: false))
        #expect(notChosen.adapt(own) == own)

        let token = OpenHABAccessTokenAdapter(connectionConfiguration: configuration(username: "oh.phone.abc", password: ""))
        #expect(token.adapt(own) == own)
    }

    // MARK: - NetworkTracker.fetchProxyURL

    @Test("The request for the proxy URL of a cloud carries its credentials")
    func proxyURLOfCloud() async throws {
        let cloud = "https://\(UUID().uuidString.lowercased()).cloud.test"
        let endpoint = try #require(URL(string: "\(cloud)/api/v1/proxyurl"))
        // A cloud gets them also if the user did not choose to always send them.
        let configuration = configuration(url: cloud, alwaysSend: false, isCloud: true)

        let proxyURL = await NetworkTracker().fetchProxyURL(for: configuration, sessionConfiguration: HeaderRecordingURLProtocol.sessionConfiguration)

        #expect(proxyURL?.absoluteString == HeaderRecordingURLProtocol.proxyURL)
        let headers = try #require(HeaderRecordingURLProtocol.headers(sentTo: endpoint))
        #expect(headers["Authorization"] == basic)
    }

    @Test("A connection that is no cloud is not asked for a proxy URL")
    func proxyURLWithoutCloud() async throws {
        let server = "http://\(UUID().uuidString.lowercased()).openhab.test"
        let endpoint = try #require(URL(string: "\(server)/api/v1/proxyurl"))

        let proxyURL = await NetworkTracker().fetchProxyURL(for: configuration(url: server), sessionConfiguration: HeaderRecordingURLProtocol.sessionConfiguration)

        #expect(proxyURL == nil)
        #expect(HeaderRecordingURLProtocol.headers(sentTo: endpoint) == nil)
    }
}
