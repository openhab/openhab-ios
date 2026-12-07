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
import OpenAPIRuntime
import OpenAPIURLSession
import OSLog

/*
 Example usage:

 ```
 ItemEventStream.startMonitoringNetwork()
 Task {
     await ItemEventStream.trackItems(["PanelDansOffice", "F1_Kitchen"])
 }
 print("Starting SSE")
 streamTask = Task { [weak self] in
     guard let self else { return }
     for await msg in await ItemEventStream.stream() {
         await MainActor.run { self.handle(msg) }
     }
 }
 ```
 */

public enum StreamOutput<Event: Sendable>: Sendable {
    case connected
    case disconnected((any Error)?) // `nil` when closed intentionally
    case event(Event)
}

public enum StateStreamMessage: Sendable, Equatable {
    case ready(uuid: String, lastEventID: String?)
    case state(item: String, state: String)
    case alive(interval: Int)
    case unknown(raw: String)
}

public actor EventStream<Event: Sendable> {
    /// Alive and Item State Chnage message structures
    private struct Alive: Decodable { let type: String; let interval: Int }
    /// Multiple items can come in a single message which makes this a little more complicated
    private struct ItemStateChanges: Decodable {
        struct Value: Decodable { let state: String }

        let wrapped: [String: Value]
        var first: (String, Value)? {
            wrapped.first
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            wrapped = try container.decode([String: Value].self)
        }
    }

    /// Items of one caller, and the connections to the servers that know them; nil for any.
    private struct TrackedItems {
        let names: Set<String>
        let servers: Set<ConnectionIdentity>?
    }

    /// The server closed the stream.
    private struct StreamEnded: LocalizedError {
        var errorDescription: String? {
            "The server closed the item event stream"
        }
    }

    /// What the server's "ready" gave one listen attempt: the id of its item list, the service the
    /// connection runs on, and the connection's configuration. The id is only valid there, and
    /// only while that attempt's stream is open.
    private struct Session {
        let id: String
        let service: OpenAPIService
        let config: ConnectionConfiguration
        let attempt: UUID
    }

    private var trackedItemsByNamespace: [String: TrackedItems] = [:]

    private var continuations = [UUID: AsyncStream<StreamOutput<Event>>.Continuation]()
    private var listenTask: Task<Void, Never>?
    private var networkMonitoringTask: Task<Void, Never>?
    private var currentConfig: ConnectionConfiguration?
    /// The current connection's session; nil from the moment the connection changes until its
    /// own "ready" arrives, so tracked items are never sent through another connection's.
    private var session: Session?
    private var lastEventTime = Date.now
    private let jsonDecoder = JSONDecoder()

    /// Whether a connection's session is open, so tracked items can be sent.
    var hasSession: Bool {
        session != nil
    }

    /// The items to ask the server of `connection` for: those of every caller whose items it
    /// knows. Item names are a home's own, two homes can share a server URL with different
    /// accounts, and while the home switches, the stream can still be connected to the previous
    /// home's server.
    func trackedItems(on connection: ConnectionConfiguration?) -> Set<String> {
        trackedItemsByNamespace.values
            .filter { tracked in
                guard let servers = tracked.servers else { return true }
                return connection.map { servers.contains($0.identity) } ?? false
            }
            .reduce(into: Set()) { $0.formUnion($1.names) }
    }

    public func stream() -> AsyncStream<StreamOutput<Event>> {
        AsyncStream { continuation in
            let id = UUID()
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                Task { [id] in
                    await self.cleanupContinuation(id)
                }
            }
        }
    }

    /// - Parameter servers: The connections that know the items, e.g. their home's
    ///   `serverConnections`. They are only asked for on one of these. Nil asks any server.
    public func setItems(_ items: [String], for namespace: String, servers: Set<ConnectionIdentity>? = nil) async {
        trackedItemsByNamespace[namespace] = TrackedItems(names: Set(items), servers: servers)
        await sendTrackedItemsIfPossible()
    }

    /// Sets items for the ``"default"`` namespace. Use ``setItems(_:for:)`` when multiple
    /// callers need to track independent sets simultaneously.
    public func trackItems(_ items: [String]) async {
        await setItems(items, for: "default")
    }

    public func startMonitoringNetworkIfNeeded(initialConnection: ConnectionInfo?) {
        updateConnection(initialConnection)

        // Keep network monitoring alive for the actor lifetime. Stop/restart
        // behaviour is handled by updateConnection cancelling listenTask.
        guard networkMonitoringTask == nil else { return }

        networkMonitoringTask = Task { [weak self] in
            guard let self else { return }
            for await state in await NetworkTracker.shared.stateStream() {
                await updateConnection(state.activeConnection)
            }
        }
    }

    private func cleanupContinuation(_ id: UUID) {
        continuations[id]?.finish()
        continuations.removeValue(forKey: id)
    }

    /// NetworkManager callback
    func updateConnection(_ info: ConnectionInfo?) {
        let newConfig = info?.configuration

        guard currentConfig != newConfig else { return }

        currentConfig = info?.configuration
        // In the same actor turn: until the new connection's "ready", nothing may go through the
        // previous connection's session.
        session = nil

        Logger.restAPI.info("Network changed – restarting SSE connection")

        listenTask?.cancel()
        listenTask = nil

        guard let cfg = currentConfig else {
            broadcast(.disconnected(nil))
            return
        }
        listenTask = Task { await listen(using: cfg) }
    }

    /// Try and send the item right away, if the connection is not up, they will be sent when its ready
    private func sendTrackedItemsIfPossible() async {
        // The items go to the server of the session they are sent through.
        guard let session else { return }
        let items = trackedItems(on: session.config)
        guard !items.isEmpty else { return }
        do {
            try await session.service.updateItemListForStateUpdates(
                connectionId: session.id,
                items: Array(items)
            )
        } catch {
            Logger.restAPI.error("Failed to update item list: \(error.localizedDescription)")
        }
    }

    private func listen(using config: ConnectionConfiguration) async {
        var backoff: TimeInterval = 1
        let maxBackoff: TimeInterval = 30

        while !Task.isCancelled {
            // The session ends with the stream of the attempt that opened it, however it ends: a
            // retry on the same connection gets a new one from its own "ready".
            let attempt = UUID()
            defer { endSession(of: attempt) }
            do {
                let service = try OpenAPIService(connectionConfiguration: config, serviceConfiguration: .sse)
                let response = try await service.initNewStateTacker()
                let eventStream = try response.ok.body.text_event_hyphen_stream.asDecodedServerSentEvents()
                broadcast(.connected)
                lastEventTime = .now

                let watchdog = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(10))
                        guard !Task.isCancelled else { return }
                        guard let self else { return }
                        await checkAliveWatchdog()
                    }
                }
                defer { watchdog.cancel() }

                for try await sse in eventStream {
                    lastEventTime = .now
                    for rawMessage in parse(sse) {
                        // A cancelled listener has been replaced, and its connection with it.
                        guard !Task.isCancelled else { return }
                        if case let .ready(id, _) = rawMessage {
                            // The session is this listener's own: its id, service and connection.
                            session = Session(id: id, service: service, config: config, attempt: attempt)
                            // Only a stream the server accepted, not one it closes at once, ends
                            // the backoff: that would reconnect every second.
                            backoff = 1
                            Task { await self.sendTrackedItemsIfPossible() }
                        }
                        if let message = rawMessage as? Event {
                            broadcast(.event(message))
                        }
                    }
                }
                // The stream ended. Cancelled, the listener has been replaced; otherwise the
                // server closed it, and the listener connects again like after any other loss.
                guard !Task.isCancelled else { return }
                throw StreamEnded()
            } catch is CancellationError {
                // normal cleanup, just return
                return
            } catch {
                // Before the backoff: the stream is gone, and with it the session's id.
                endSession(of: attempt)
                broadcast(.disconnected(error))
                // give a little time before we try connecting again
                Logger.restAPI.error("SSE error: \(error.localizedDescription, privacy: .public) – retrying in \(backoff, privacy: .public)s")
                try? await Task.sleep(for: .seconds(backoff))
                backoff = min(backoff * 2, maxBackoff)
            }
        }
    }

    private func endSession(of attempt: UUID) {
        guard session?.attempt == attempt else { return }
        session = nil
    }

    /// Reconnects if no SSE events have been received for 30 seconds.
    /// The server sends ALIVE heartbeats every ~10 s, so 30 s of silence
    /// indicates a silently dead connection (e.g. after a server restart).
    private func checkAliveWatchdog() {
        guard Date.now.timeIntervalSince(lastEventTime) > 30 else { return }
        Logger.restAPI.warning("Item SSE watchdog: no events for 30 s, reconnecting")
        restartListening()
    }

    private func restartListening() {
        guard let cfg = currentConfig else {
            broadcast(.disconnected(nil))
            return
        }
        session = nil
        listenTask?.cancel()
        listenTask = Task { await listen(using: cfg) }
    }

    private func broadcast(_ msg: StreamOutput<Event>) {
        continuations.values.forEach { $0.yield(msg) }
    }

    private func parse(_ sse: ServerSentEvent) -> [StateStreamMessage] {
        switch sse.event ?? "" {
        case "ready":
            if let uuid = sse.data {
                return [.ready(uuid: uuid, lastEventID: sse.id)]
            }
        case "alive":
            if let data = sse.data!.data(using: String.Encoding.utf8),
               let obj = try? jsonDecoder.decode(
                   Alive.self, from: data
               ) {
                return [.alive(interval: obj.interval)]
            }
        default:
            // sometime message omit the `event:` field and send only `data:` with the JSON.
            if let data = sse.data?.data(using: String.Encoding.utf8),
               let changes = try? jsonDecoder.decode(ItemStateChanges.self, from: data) {
                return changes.wrapped.map { key, value in
                    .state(item: key, state: value.state)
                }
            }
        }
        return [.unknown(raw: sse.data ?? "nil")]
    }
}

/// Helper so callers can just use `ItemEventStream` and not  EventStream<StateStreamMessage>
public typealias ItemEventStream = EventStream<StateStreamMessage>

public extension ItemEventStream {
    static let shared = ItemEventStream()
    /// helper function so callers can write something like:
    /// `await ItemEventStream.trackItems(["KitchenLight"])`.
    nonisolated static func trackItems(_ items: [String]) async {
        await shared.trackItems(items)
    }

    nonisolated static func setItems(_ items: [String], for namespace: String, servers: Set<ConnectionIdentity>? = nil) async {
        await shared.setItems(items, for: namespace, servers: servers)
    }

    static func startMonitoringNetwork(initialConnection: ConnectionInfo? = nil) async {
        await shared.startMonitoringNetworkIfNeeded(initialConnection: initialConnection)
    }
}

#if DEBUG
extension EventStream {
    /// Opens a session as a "ready" on `config` would, for tests.
    func startSession(id: String, on config: ConnectionConfiguration) {
        guard let service = try? OpenAPIService(connectionConfiguration: config, serviceConfiguration: .sse) else { return }
        currentConfig = config
        session = Session(id: id, service: service, config: config, attempt: UUID())
    }
}
#endif
