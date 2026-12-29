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
import Observation
import OpenHABCore
import os.log

#if DEBUG
/// The `UITestServer` launch environment: `{"version":"5.0.0","endpoints":["items"],"pages":[{"uid":"kitchen","label":"Kitchen","visibleTo":["role:user"]}]}`.
struct UITestServerFixture: Decodable {
    struct Page: Decodable {
        let uid: String
        let label: String
        let icon: String?
        let visibleTo: [String]?
    }

    struct Sitemap: Decodable {
        let name: String
        let label: String
        let icon: String?
    }

    let version: String?
    let endpoints: [String]
    let pages: [Page]?
    /// Sitemaps for the menu to list. The sitemap itself is still loaded from the active connection.
    let sitemaps: [Sitemap]?
    /// Whether the server refuses the sign-in: for the pages, sitemaps and tiles.
    let refusesSignIn: Bool?

    var menuSitemaps: [OpenHABSitemap] {
        (sitemaps ?? []).map { OpenHABSitemap(name: $0.name, icon: $0.icon ?? "", label: $0.label, link: "", page: nil) }
    }

    var server: MainUIServer {
        MainUIServer(version: version.flatMap { OpenHABVersion($0) }, endpoints: Set(endpoints))
    }

    var menuPages: [OpenHABUIPage] {
        (pages ?? []).enumerated().map { index, page in
            OpenHABUIPage(
                uid: page.uid,
                label: page.label,
                icon: page.icon ?? "",
                order: OpenHABUIPage.defaultOrder + index,
                url: "/page/\(page.uid)",
                visibleTo: page.visibleTo ?? []
            )
        }
    }

    init?(json: String) {
        guard let fixture = try? JSONDecoder().decode(Self.self, from: Data(json.utf8)) else { return nil }
        self = fixture
    }
}
#endif

/// Provides menu data (sitemaps, tiles, pages) for the navigation menu.
/// Extracted from DrawerView for testability and reuse.
/// `@Observable` so an open menu re-renders as soon as a fetch completes.
@MainActor
@Observable
class MenuDataService {
    /// What the menu loads. Each part has its own task, so a slow one does not hold back the others.
    enum Part: String, CaseIterable {
        case server, sitemaps, tiles, pages
    }

    var sitemaps: [OpenHABSitemap] = []
    var uiTiles: [OpenHABUiTile] = []
    var uiPages: [OpenHABUIPage] = []
    /// The parts the server refused the sign-in for when last asked. The menu says so in their
    /// place instead of leaving them out without a word.
    private(set) var signInRefusedParts: Set<Part> = []
    /// What `GET /rest/` said about the server. Nil until it has, and again after a home switch.
    var server: MainUIServer?
    /// The loads in progress, at most one per part: starting a load cancels the one before it.
    private var loadTasks: [Part: Task<Void, Never>] = [:]
    /// `true` while any part is loading.
    var isLoading: Bool {
        !loadTasks.isEmpty
    }

    /// `true` while `MainActorNetworkTracker` reports an active connection.
    private(set) var isConnected = false

    /// The connection the tracker's stream last fetched for. The tracker reports every change,
    /// so one connection arrives several times as it goes from connecting to connected; only
    /// the first should fetch.
    private var streamFetchedConnection: ConnectionInfo?

    #if DEBUG
    /// How often `reload()` ran, so a UI test can tell that a pull-to-refresh reloaded the menu.
    private(set) var reloadCount = 0

    #endif

    #if DEBUG
    /// Set by `injectForUITest`: what the test put in is not replaced by what a server says.
    private var isUITestInjected = false

    #endif

    init(networkTracker: NetworkTracker = .shared) {
        // Observe connection changes via NetworkTracker.stateStream() —
        // an AsyncStream that delivers one coherent NetworkState per change.
        // A new connection cancels the load of the one before it, so only the latest one is ever shown.
        Task { [weak self] in
            for await state in await networkTracker.stateStream() {
                guard let self else { break }
                // New connection: fetch without wiping first so the menu stays
                // populated until fresh data arrives.
                if let connection = connectionToFetch(for: state) {
                    load(from: connection)
                }
            }
        }
    }

    /// Filters out `_default` sitemap when others exist, then sorts per user preference.
    static func filterAndSortSitemaps(_ sitemaps: [OpenHABSitemap]) async -> [OpenHABSitemap] {
        let sortBy = await SortSitemapsOrder(rawValue: (Preferences.shared.currentHomePreferences).sortSitemapsBy) ?? .label
        return filterAndSortSitemaps(sitemaps, sortBy: sortBy)
    }

    /// Filters and sorts sitemaps with an explicit sort order. Pure function for testing.
    static func filterAndSortSitemaps(_ sitemaps: [OpenHABSitemap], sortBy: SortSitemapsOrder) -> [OpenHABSitemap] {
        var result = sitemaps
        if result.last?.name == "_default", result.count > 1 {
            result = Array(result.dropLast())
        }
        switch sortBy {
        case .label:
            result.sort { $0.label < $1.label }
        case .name:
            result.sort { $0.name < $1.name }
        }
        return result
    }

    #if DEBUG

    /// Stands in for what the server returns, so UI tests need no server.
    func injectForUITest(server: MainUIServer, pages: [OpenHABUIPage], sitemaps: [OpenHABSitemap] = [], signInRefused: Set<Part> = []) {
        isUITestInjected = true
        self.server = server
        uiPages = pages
        self.sitemaps = sitemaps
        signInRefusedParts = signInRefused
    }

    #endif

    /// Records `state` and returns the connection to fetch the menu from, or nil when there is
    /// nothing new: no connection, or the one already fetched for.
    func connectionToFetch(for state: NetworkState) -> ConnectionInfo? {
        isConnected = state.activeConnection != nil
        // Connection loss: retain the last-good snapshot, but fetch again on reconnect.
        guard let connection = state.activeConnection else {
            streamFetchedConnection = nil
            return nil
        }
        guard connection != streamFetchedConnection else { return nil }
        streamFetchedConnection = connection
        return connection
    }

    /// Stops the load in progress and clears all data immediately (use for user-initiated refresh or explicit resets).
    func clearAll() {
        #if DEBUG
        if isUITestInjected {
            return
        }
        #endif
        cancelLoad()
        sitemaps = []
        uiTiles = []
        uiPages = []
        signInRefusedParts = []
    }

    /// Call on home switch: cancels the loads and clears the data.
    /// Does NOT start an eager fetch — `MainActorNetworkTracker.shared.activeConnection`
    /// still belongs to the old home at this point (the NetworkConnectionService
    /// re-evaluates asynchronously). The `init()` Combine subscription fires once the
    /// tracker reconnects to the new home and handles all fetching from there.
    func clearForHomeSwitch() {
        #if DEBUG
        if isUITestInjected {
            return
        }
        #endif
        clearAll()
        server = nil
        isConnected = false
        // The new home may share the old one's server; its menu still has to be fetched.
        streamFetchedConnection = nil
    }

    /// Returns the display label for a tile or page URL, or an empty string if not found.
    func label(forURL url: String) -> String {
        if let tile = uiTiles.first(where: { $0.url == url }) {
            return tile.name
        }
        if let page = uiPages.first(where: { $0.url == url }) {
            return page.label
        }
        return ""
    }

    /// Empties the menu and fetches it again from the active connection (header reload button,
    /// saved preferences). Without a connection it keeps what it has, as on connection loss:
    /// nothing would fill an emptied menu until the next connection change.
    func clearAndReload(networkTracker: MainActorNetworkTracker = .shared) {
        guard let connection = networkTracker.activeConnection else { return }
        clearAll()
        load(from: connection)
    }

    /// Re-fetches all menu data from the currently active connection without clearing,
    /// so the menu stays populated until fresh data arrives (pull-to-refresh, menu open).
    /// Returns when all parts are loaded. A cancelled caller does not cancel the loads: they are
    /// tasks of their own, which only a newer load or a reset cancels.
    func reload(networkTracker: MainActorNetworkTracker = .shared) async {
        #if DEBUG
        reloadCount += 1
        #endif
        guard let connection = networkTracker.activeConnection else { return }
        load(from: connection)
        for task in Array(loadTasks.values) {
            await task.value
        }
    }

    /// What pull-to-refresh runs.
    func refresh(networkTracker: MainActorNetworkTracker = .shared) async {
        await reload(networkTracker: networkTracker)
    }

    /// Starts loading every part of the menu, each in a task of its own, and cancels the loads before.
    private func load(from connection: ConnectionInfo) {
        #if DEBUG
        if isUITestInjected {
            return
        }
        #endif
        let service: OpenAPIService
        do {
            service = try OpenAPIService(connectionConfiguration: connection.configuration)
        } catch {
            Logger.drawerView.error("Failed to initialize OpenAPIService: \(error.localizedDescription)")
            // Retain existing snapshot on connection-level failure.
            return
        }
        let rootUrl = connection.configuration.url
        // What `GET /rest/` says about the server: its version and endpoints, which decide what
        // the Main UI entries of the menu offer (chat, administration, sign-in).
        start(.server, fetch: { try await MainUIServer(service.getRoot()) }, apply: { self.server = $0 })
        start(
            .sitemaps,
            fetch: { try await Self.filterAndSortSitemaps(service.openHABSitemaps()) },
            apply: { self.sitemaps = $0 }
        )
        start(.tiles, fetch: { try await service.getUITiles() }, apply: { self.uiTiles = $0 })
        start(.pages, fetch: { try await service.getUIPages(rootUrl: rootUrl) }, apply: { self.uiPages = $0 })
    }

    /// Whether the server refused the sign-in when last asked for `part`.
    func isSignInRefused(for part: Part) -> Bool {
        signInRefusedParts.contains(part)
    }

    /// `part` arrived, so the sign-in for it was not refused.
    func loaded(_ part: Part) {
        signInRefusedParts.remove(part)
    }

    /// A refused sign-in empties `part`: the server no longer shows it to this user, so the menu
    /// must not either, and says so in its place. Any other failure leaves what the menu has.
    ///
    /// Only the load of the active connection gets here: `load(from:)` is only called with it,
    /// and a change of connection cancels the load before, which then never reaches the menu.
    func failed(_ part: Part, with error: any Error) {
        guard case OpenAPIServiceError.unAuthorized = error else {
            signInRefusedParts.remove(part)
            return
        }
        switch part {
        case .sitemaps: sitemaps = []
        case .tiles: uiTiles = []
        case .pages: uiPages = []
        // What is known of the server stays: without it the menu would not know what to offer.
        case .server: break
        }
        signInRefusedParts.insert(part)
    }

    /// Runs one part's fetch in its own task and hands the result to `apply`, or the error to
    /// `failed(_:with:)`.
    private func start<Value>(_ part: Part,
                              fetch: @escaping @MainActor () async throws -> Value,
                              apply: @escaping @MainActor (Value) -> Void) {
        loadTasks[part]?.cancel()
        loadTasks[part] = Task {
            let result: Result<Value, any Error>
            do {
                result = try await .success(fetch())
            } catch {
                Logger.drawerView.error("Failed to fetch \(String(describing: part)): \(String(describing: error))")
                result = .failure(error)
            }
            // Critical section: from the last cancellation check to handing over the data there is
            // no suspension point, and this class is on the main actor, so no other load can run in
            // between. A cancelled load never reaches the menu, and the one that replaced it, or
            // the reset that cancelled it, owns `loadTasks[part]`.
            guard !Task.isCancelled else { return }
            switch result {
            case let .success(value):
                apply(value)
                loaded(part)
            case let .failure(error):
                failed(part, with: error)
            }
            loadTasks[part] = nil
        }
    }

    private func cancelLoad() {
        for task in loadTasks.values {
            task.cancel()
        }
        loadTasks = [:]
    }
}
