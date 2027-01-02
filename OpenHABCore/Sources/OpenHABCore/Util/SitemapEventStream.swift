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
import OSLog

public enum SitemapSseError: Error, Equatable {
    case unsupported
}

public enum SitemapEventMessage: Sendable {
    case alive
    case sitemapChanged(sitemap: String?, pageId: String?)
    case widget(OpenHABSitemapWidgetEvent)
    case unknown(raw: String)
}

public actor SitemapEventStream {
    private struct Target: Equatable {
        let sitemap: String
        let pageId: String
        /// The home the sitemap belongs to, or nil for any. A sitemap is named by its home's
        /// server: another home's server does not know it.
        let homeId: UUID?

        func belongs(toHome connectionHomeId: UUID?) -> Bool {
            homeId.map { $0 == connectionHomeId } ?? true
        }
    }

    /// How long the stream may stay silent before it counts as dead. The server's only regular
    /// event is ALIVE, sent every 2 minutes, so this allows for one that gets lost.
    static let defaultIdleTimeout: Duration = .seconds(300)

    private var continuations = [UUID: AsyncStream<StreamOutput<SitemapEventMessage>>.Continuation]()
    private var listenTask: Task<Void, Never>?
    private var networkMonitoringTask: Task<Void, Never>?
    private var currentConfig: ConnectionConfiguration?
    /// The home the current connection was made for.
    private var currentHomeId: UUID?
    private var currentTarget: Target?
    private var isStopped = false
    private var lastEventTime = ContinuousClock.now
    private let idleTimeout: Duration
    private let makeService: @Sendable (ConnectionConfiguration) throws -> any OpenAPIServiceProtocol

    /// Whether an SSE connection is running or being set up.
    var isListening: Bool {
        listenTask != nil
    }

    var hasConsumers: Bool {
        !continuations.isEmpty
    }

    public init(makeService: @escaping @Sendable (ConnectionConfiguration) throws -> any OpenAPIServiceProtocol = {
        try OpenAPIService(connectionConfiguration: $0, serviceConfiguration: .sse)
    }) {
        self.init(idleTimeout: Self.defaultIdleTimeout, makeService: makeService)
    }

    init(idleTimeout: Duration,
         makeService: @escaping @Sendable (ConnectionConfiguration) throws -> any OpenAPIServiceProtocol) {
        self.idleTimeout = idleTimeout
        self.makeService = makeService
    }

    /// - Parameter homeId: The home of `sitemap`. On a connection made for any other home the
    ///   stream does not listen. Nil listens on any connection.
    public func stream(sitemap: String,
                       pageId: String,
                       homeId: UUID? = nil) -> AsyncStream<StreamOutput<SitemapEventMessage>> {
        isStopped = false
        let target = Target(sitemap: sitemap, pageId: pageId, homeId: homeId)
        if currentTarget != target {
            Logger.restAPI.info("Sitemap SSE target set to \(sitemap)/\(pageId)")
            currentTarget = target
            listenTask?.cancel()
            listenTask = nil
        }

        // Flush stale continuations synchronously before registering a new one.
        // Because stream(sitemap:pageId:) is actor-isolated this is atomic — no race with broadcast().
        continuations.values.forEach { $0.finish() }
        continuations.removeAll()

        let stream = AsyncStream<StreamOutput<SitemapEventMessage>> { continuation in
            let id = UUID()
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                Task { [id] in
                    await self.cleanupContinuation(id)
                }
            }
        }

        // Always ensure the listen task is running, even when the target didn't change.
        // cleanupContinuation may have cancelled it when the last consumer left.
        restartListeningIfNeeded()
        return stream
    }

    public func stop() {
        isStopped = true
        currentTarget = nil
        listenTask?.cancel()
        listenTask = nil
    }

    public func startMonitoringNetworkIfNeeded(initialConnection: ConnectionInfo?) {
        updateConnection(initialConnection)

        // Keep network monitoring alive for the actor lifetime. Stop/restart
        // behavior is handled by updateConnection cancelling listenTask.
        guard networkMonitoringTask == nil else { return }

        networkMonitoringTask = Task { [weak self] in
            for await state in await NetworkTracker.shared.stateStream() {
                guard let self else { return }
                await updateConnection(state.activeConnection)
            }
        }
    }

    private func cleanupContinuation(_ id: UUID) {
        continuations[id]?.finish()
        continuations.removeValue(forKey: id)
        if continuations.isEmpty {
            listenTask?.cancel()
            listenTask = nil
        }
    }

    func updateConnection(_ info: ConnectionInfo?) {
        let newConfig = info?.configuration

        guard currentConfig != newConfig || currentHomeId != info?.homeId else { return }

        currentConfig = info?.configuration
        currentHomeId = info?.homeId

        Logger.restAPI.info("Network changed – restarting sitemap SSE connection")

        listenTask?.cancel()
        listenTask = nil

        restartListeningIfPossible()
    }

    /// Starts listening unless already listening. Like `restartListeningIfPossible()`, it needs a
    /// consumer: a network change or the watchdog must not reopen a connection nobody reads, e.g.
    /// for a page that is off screen.
    private func restartListeningIfNeeded() {
        guard !isStopped, !continuations.isEmpty, listenTask == nil else { return }
        guard let cfg = currentConfig, let target = currentTarget, target.belongs(toHome: currentHomeId) else { return }
        Logger.restAPI.info("Starting sitemap SSE listener for \(target.sitemap)/\(target.pageId)")
        listenTask = Task { await listen(using: cfg, target: target) }
    }

    private func restartListeningIfPossible() {
        guard !isStopped, !continuations.isEmpty else { return }
        guard let cfg = currentConfig, let target = currentTarget else {
            broadcast(.disconnected(nil))
            return
        }
        // The connection is another home's, whose server does not know this sitemap: the
        // consumer starts a stream for that home's own sitemap once it has one.
        guard target.belongs(toHome: currentHomeId) else {
            Logger.restAPI.info("Sitemap SSE: \(target.sitemap) does not belong to the connection's home, not listening")
            listenTask?.cancel()
            listenTask = nil
            return
        }
        Logger.restAPI.info("Starting sitemap SSE listener for \(target.sitemap)/\(target.pageId)")
        listenTask?.cancel()
        listenTask = Task { await listen(using: cfg, target: target) }
    }

    private func listen(using config: ConnectionConfiguration, target: Target) async {
        var backoff: TimeInterval = 1
        let maxBackoff: TimeInterval = 30

        while !Task.isCancelled {
            do {
                let service = try makeService(config)
                guard let subscriptionId = try await service.openHABcreateSubscription() else {
                    throw SitemapSseError.unsupported
                }
                Logger.restAPI.info("Sitemap SSE subscription created: \(subscriptionId, privacy: .public)")

                let eventStream = try await service.openHABSitemapWidgetEvents(
                    subscriptionid: subscriptionId,
                    sitemap: target.sitemap,
                    pageId: target.pageId
                )

                broadcast(.connected)
                backoff = 1 // Reset backoff on successful connection
                lastEventTime = .now

                let watchdog = Task { [weak self, idleTimeout] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: idleTimeout / 10)
                        guard !Task.isCancelled else { return }
                        guard let self else { return }
                        await checkAliveWatchdog()
                    }
                }
                defer { watchdog.cancel() }

                for try await message in eventStream {
                    lastEventTime = .now
                    broadcast(.event(message))
                }

                // Stream ended unexpectedly; trigger reconnect.
                throw URLError(.networkConnectionLost)
            } catch is CancellationError {
                return
            } catch {
                // A cancelled request can also end in another error, e.g. the empty 204 response
                // LoggingMiddleware returns for it. A cancelled listener has been replaced or
                // stopped, and must not report a disconnection.
                guard !Task.isCancelled else { return }
                broadcast(.disconnected(error))
                Logger.restAPI.error("Sitemap SSE error: \(error.localizedDescription, privacy: .public) – retrying in \(backoff, privacy: .public)s")
                try? await Task.sleep(for: .seconds(backoff))
                backoff = min(backoff * 2, maxBackoff)
            }
        }
    }

    /// Restarts a connection that has been silent for `idleTimeout`, e.g. after a server restart.
    /// Reports it as disconnected, so the consumer reloads the page: changes since the connection
    /// died are not sent again.
    private func checkAliveWatchdog() {
        guard ContinuousClock.now - lastEventTime > idleTimeout else { return }
        let timeout = idleTimeout.formatted()
        Logger.restAPI.warning("Sitemap SSE watchdog: no events for \(timeout, privacy: .public), reconnecting")
        broadcast(.disconnected(nil))
        restartListeningIfPossible()
    }

    private func broadcast(_ msg: StreamOutput<SitemapEventMessage>) {
        continuations.values.forEach { $0.yield(msg) }
    }
}
