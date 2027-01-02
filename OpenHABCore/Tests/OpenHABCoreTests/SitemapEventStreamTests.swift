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

import Foundation
@testable import OpenHABCore
import os
import Testing

private actor Messages {
    private(set) var connections = 0
    private(set) var disconnections = 0

    func append(_ message: StreamOutput<SitemapEventMessage>) {
        switch message {
        case .connected: connections += 1
        case .disconnected: disconnections += 1
        case .event: break
        }
    }
}

/// The servers the stream made a service for, in order.
private final class Servers: Sendable {
    private let lock = OSAllocatedUnfairLock<[String]>(initialState: [])

    var urls: [String] {
        lock.withLock { $0 }
    }

    func append(_ url: String) {
        lock.withLock { $0.append(url) }
    }
}

/// Holds each event request open until it is cancelled, then fails it the way LoggingMiddleware
/// does: with an error that isn't a `CancellationError`.
private actor WaitingEventsService: OpenAPIServiceProtocol {
    struct Unused: Error {}

    private(set) var requests = 0
    private let connectsSilently: Bool

    /// - Parameter connectsSilently: Connects at once and then never sends an event.
    init(connectsSilently: Bool = false) {
        self.connectsSilently = connectsSilently
    }

    func openHABcreateSubscription() -> String? {
        "subscription"
    }

    func openHABSitemapWidgetEvents(subscriptionid: String, sitemap: String, pageId: String)
        async throws -> any AsyncSequence<SitemapEventMessage, any Error> & Sendable {
        requests += 1
        if connectsSilently {
            return AsyncThrowingStream<SitemapEventMessage, any Error> { _ in }
        }
        try? await Task.sleep(for: .seconds(60))
        throw URLError(.badServerResponse)
    }

    func getRootVersion() throws -> Int {
        throw Unused()
    }

    func getRoot() throws -> OpenHABServerProperties {
        throw Unused()
    }

    func sendItemCommand(itemname: String, command: String, sourcePrefix: String?, deviceId: String?) throws {
        throw Unused()
    }

    func updateItemState(itemname: String, with: String, sourcePrefix: String?, deviceId: String?) throws {
        throw Unused()
    }

    func getItems() throws -> [OpenHABItem] {
        throw Unused()
    }

    func getItems(query: Operations.getItems.Input.Query) throws -> [OpenHABItem] {
        throw Unused()
    }

    func getItemByName(id: String) throws -> OpenHABItem? {
        throw Unused()
    }

    func pollDataForPage(sitemapname: String, pageId: String, longPolling: Bool) throws -> OpenHABPage? {
        throw Unused()
    }

    func runNow(ruleUID: String, payload: [String: any Sendable]) throws {
        throw Unused()
    }

    func openHABEvents(topics: String?) throws -> any AsyncSequence<OpenHABEvent, any Error> & Sendable {
        throw Unused()
    }
}

struct SitemapEventStreamTests {
    @Test("A network change reconnects the stream while someone reads it")
    func reconnectsWithConsumer() async throws {
        let stream = SitemapEventStream { _ in throw URLError(.notConnectedToInternet) }
        await stream.updateConnection(connection("http://local"))
        let consumer = Task { for await _ in await stream.stream(sitemap: "home", pageId: "home") {} }
        defer { consumer.cancel() }
        try await waitUntil { await stream.isListening }

        await stream.updateConnection(connection("http://remote"))

        #expect(await stream.isListening)
    }

    @Test("A network change doesn't reopen the stream once the last consumer has left")
    func staysClosedWithoutConsumers() async throws {
        let stream = SitemapEventStream { _ in throw URLError(.notConnectedToInternet) }
        await stream.updateConnection(connection("http://local"))
        let consumer = Task { for await _ in await stream.stream(sitemap: "home", pageId: "home") {} }
        try await waitUntil { await stream.isListening }
        consumer.cancel()
        try await waitUntil { await !stream.hasConsumers }
        try await waitUntil { await !stream.isListening }

        await stream.updateConnection(connection("http://remote"))

        #expect(await !stream.isListening)
    }

    @Test("A replaced listener doesn't report its cancelled request as a disconnection")
    func cancelledListenerStaysSilent() async throws {
        let service = WaitingEventsService()
        let stream = SitemapEventStream { _ in service }
        await stream.updateConnection(connection("http://local"))
        let messages = Messages()
        let consumer = Task {
            for await message in await stream.stream(sitemap: "home", pageId: "home") {
                await messages.append(message)
            }
        }
        defer { consumer.cancel() }
        try await waitUntil { await service.requests == 1 }

        await stream.updateConnection(connection("http://remote"))
        try await waitUntil { await service.requests == 2 }
        try await Task.sleep(for: .milliseconds(50))

        #expect(await messages.disconnections == 0)
    }

    @Test("A connection made for another home doesn't ask its server for this home's sitemap")
    func staysClosedOnOtherHomesConnection() async throws {
        let service = WaitingEventsService()
        let servers = Servers()
        let stream = SitemapEventStream { config in
            servers.append(config.url)
            return service
        }
        let home = UUID()
        await stream.updateConnection(connection("http://local", home: home))
        let consumer = Task {
            for await _ in await stream.stream(sitemap: "home", pageId: "home", homeId: home) {}
        }
        defer { consumer.cancel() }
        try await waitUntil { await service.requests == 1 }

        // Two homes can share a server: the home, not the URL, decides.
        await stream.updateConnection(connection("http://local", home: UUID()))
        try await Task.sleep(for: .milliseconds(50))

        #expect(await !stream.isListening)
        #expect(servers.urls == ["http://local"])
    }

    @Test("A connection to another server of the same home reconnects the stream")
    func reconnectsOnSameHomesServer() async throws {
        let service = WaitingEventsService()
        let servers = Servers()
        let stream = SitemapEventStream { config in
            servers.append(config.url)
            return service
        }
        let home = UUID()
        await stream.updateConnection(connection("http://local", home: home))
        let consumer = Task {
            for await _ in await stream.stream(sitemap: "home", pageId: "home", homeId: home) {}
        }
        defer { consumer.cancel() }
        try await waitUntil { await service.requests == 1 }

        await stream.updateConnection(connection("http://remote", home: home))
        try await waitUntil { await service.requests == 2 }

        #expect(servers.urls == ["http://local", "http://remote"])
    }

    /// The consumer reloads its page on the connection after a disconnection, which brings back
    /// the changes that a dead connection lost.
    @Test("Reconnecting a silent stream reports the disconnection")
    func silentStreamReconnects() async throws {
        let service = WaitingEventsService(connectsSilently: true)
        let stream = SitemapEventStream(idleTimeout: .milliseconds(100)) { _ in service }
        await stream.updateConnection(connection("http://local"))
        let messages = Messages()
        let consumer = Task {
            for await message in await stream.stream(sitemap: "home", pageId: "home") {
                await messages.append(message)
            }
        }
        defer { consumer.cancel() }

        try await waitUntil { await messages.connections >= 2 }

        #expect(await messages.disconnections >= 1)
    }

    /// The server's only regular event is ALIVE, every 2 minutes.
    @Test("A quiet stream outlasts more than one missed ALIVE event")
    func idleTimeoutFitsServer() {
        #expect(SitemapEventStream.defaultIdleTimeout > .seconds(2 * 120))
    }

    private func connection(_ url: String, home: UUID? = nil) -> ConnectionInfo {
        ConnectionInfo(configuration: ConnectionConfiguration(url: url, username: "", password: "", priority: 0), version: 3, homeId: home)
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0 ..< 200 {
            if await condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Condition not met within 2 seconds")
    }
}
