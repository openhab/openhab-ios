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

// MARK: - Connection symbol logic

@Suite("InlineHomePickerView.connectionSymbols")
@MainActor
struct ConnectionSymbolTests {
    @Test("Demo mode yields no symbols")
    func demoModeYieldsEmpty() throws {
        let prefs = try makePrefs(demomode: true)
        #expect(InlineHomePickerView.connectionSymbols(for: prefs).isEmpty)
    }

    @Test("No local URL and cloud disabled yields no symbols")
    func noConnectionsYieldsEmpty() throws {
        let prefs = try makePrefs()
        #expect(InlineHomePickerView.connectionSymbols(for: prefs).isEmpty)
    }

    @Test("Local URL configured yields wifi symbol")
    func localURLYieldsWifi() throws {
        let prefs = try makePrefs(localURL: "http://192.168.1.1:8080")
        #expect(InlineHomePickerView.connectionSymbols(for: prefs) == [.wifi])
    }

    @Test("Cloud enabled with username and password yields cloudFill")
    func cloudWithCredentialsYieldsCloudFill() throws {
        let prefs = try makePrefs(remoteUsername: "user@example.com", remotePassword: "secret", cloudEnabled: true)
        #expect(InlineHomePickerView.connectionSymbols(for: prefs) == [.cloudFill])
    }

    @Test("Cloud enabled without username yields cloudSlash")
    func cloudWithoutUsernameYieldsCloudSlash() throws {
        let prefs = try makePrefs(cloudEnabled: true)
        #expect(InlineHomePickerView.connectionSymbols(for: prefs) == [.cloudSlash])
    }

    @Test("Cloud enabled with username but no password yields cloudSlash")
    func cloudWithUsernameButNoPasswordYieldsCloudSlash() throws {
        let prefs = try makePrefs(remoteUsername: "user@example.com", cloudEnabled: true)
        #expect(InlineHomePickerView.connectionSymbols(for: prefs) == [.cloudSlash])
    }

    @Test("Cloud enabled with empty URL yields cloudSlash")
    func cloudWithEmptyURLYieldsCloudSlash() throws {
        let prefs = try makePrefs(remoteURL: "", remoteUsername: "user@example.com", remotePassword: "secret", cloudEnabled: true)
        #expect(InlineHomePickerView.connectionSymbols(for: prefs) == [.cloudSlash])
    }

    @Test("Local URL plus cloud with credentials yields wifi and cloudFill")
    func localAndCloudWithCredentials() throws {
        let prefs = try makePrefs(localURL: "http://192.168.1.1:8080", remoteUsername: "user@example.com", remotePassword: "secret", cloudEnabled: true)
        #expect(InlineHomePickerView.connectionSymbols(for: prefs) == [.wifi, .cloudFill])
    }

    @Test("Local URL plus cloud without credentials yields wifi and cloudSlash")
    func localAndCloudWithoutCredentials() throws {
        let prefs = try makePrefs(localURL: "http://192.168.1.1:8080", cloudEnabled: true)
        #expect(InlineHomePickerView.connectionSymbols(for: prefs) == [.wifi, .cloudSlash])
    }

    // MARK: - Helper

    /// Constructs a `HomePreferences` via JSON decoding, which is the only way to
    /// create one from outside `OpenHABCore` (the memberwise init is fileprivate).
    private func makePrefs(demomode: Bool = false,
                           localURL: String = "",
                           remoteURL: String = "https://myopenhab.org",
                           remoteUsername: String = "",
                           remotePassword: String = "",
                           cloudEnabled: Bool = false) throws -> HomePreferences {
        let json = """
        {
            "id": "\(UUID().uuidString)",
            "demomode": \(demomode),
            "localConnectionConfig": {"url": "\(localURL)"},
            "remoteConnectionConfig": {
                "url": "\(remoteURL)",
                "username": "\(remoteUsername)",
                "password": "\(remotePassword)",
                "supportsNotifications": \(cloudEnabled)
            }
        }
        """
        return try JSONDecoder().decode(HomePreferences.self, from: Data(json.utf8))
    }
}

@Suite("MenuDataService")
@MainActor
struct MenuDataTests {
    /// A source that answers what the test gives it.
    private final class StubSource: MenuDataSource {
        var pages: [OpenHABUIPage] = []
        var sitemaps: [OpenHABSitemap] = []
        var refusesSignIn = false

        func fetchServer() -> MainUIServer {
            MainUIServer(version: OpenHABVersion(major: 5, minor: 2), endpoints: ["items"])
        }

        func fetchSitemaps() -> [OpenHABSitemap] {
            sitemaps
        }

        func fetchTiles() -> [OpenHABUiTile] {
            [OpenHABUiTile(name: "Tile", url: "/ui/tile", imageUrl: "")]
        }

        func fetchPages() throws -> [OpenHABUIPage] {
            if refusesSignIn {
                throw OpenAPIServiceError.unAuthorized
            }
            return pages
        }
    }

    // MARK: - Sitemap filtering

    @Test("Filters out _default sitemap when others exist")
    func filtersDefaultSitemap() {
        let sitemaps = [
            makeSitemap(name: "home", label: "Home"),
            makeSitemap(name: "garden", label: "Garden"),
            makeSitemap(name: "_default", label: "Default")
        ]
        let result = MenuDataService.filterAndSortSitemaps(sitemaps, sortBy: .name)
        #expect(result.count == 2)
        #expect(result.allSatisfy { $0.name != "_default" })
    }

    @Test("Keeps _default when it is the only sitemap")
    func keepsDefaultWhenAlone() {
        let sitemaps = [
            makeSitemap(name: "_default", label: "Default")
        ]
        let result = MenuDataService.filterAndSortSitemaps(sitemaps, sortBy: .name)
        #expect(result.count == 1)
        #expect(result[0].name == "_default")
    }

    @Test("Does not filter _default if it is not the last element")
    func defaultNotLastIsKept() {
        let sitemaps = [
            makeSitemap(name: "_default", label: "Default"),
            makeSitemap(name: "home", label: "Home")
        ]
        let result = MenuDataService.filterAndSortSitemaps(sitemaps, sortBy: .name)
        // _default is not last, so it stays
        #expect(result.count == 2)
    }

    // MARK: - Sitemap sorting

    @Test("Sorts sitemaps by label")
    func sortsByLabel() {
        let sitemaps = [
            makeSitemap(name: "z_name", label: "Zebra"),
            makeSitemap(name: "a_name", label: "Alpha"),
            makeSitemap(name: "m_name", label: "Middle")
        ]
        let result = MenuDataService.filterAndSortSitemaps(sitemaps, sortBy: .label)
        #expect(result.map(\.label) == ["Alpha", "Middle", "Zebra"])
    }

    @Test("Sorts sitemaps by name")
    func sortsByName() {
        let sitemaps = [
            makeSitemap(name: "z_name", label: "Zebra"),
            makeSitemap(name: "a_name", label: "Alpha"),
            makeSitemap(name: "m_name", label: "Middle")
        ]
        let result = MenuDataService.filterAndSortSitemaps(sitemaps, sortBy: .name)
        #expect(result.map(\.name) == ["a_name", "m_name", "z_name"])
    }

    @Test("Empty sitemaps returns empty")
    func emptySitemaps() {
        let result = MenuDataService.filterAndSortSitemaps([], sortBy: .label)
        #expect(result.isEmpty)
    }

    // MARK: - State machine

    @Test("clearAll empties all collections")
    func clearAllEmptiesCollections() {
        let service = MenuDataService()
        service.sitemaps = [makeSitemap(name: "a", label: "A")]
        service.uiTiles = [makeUITile()]
        service.uiPages = [makeUIPage()]
        service.clearAll()
        #expect(service.sitemaps.isEmpty)
        #expect(service.uiTiles.isEmpty)
        #expect(service.uiPages.isEmpty)
    }

    @Test("reload without an active connection keeps the current snapshot")
    func reloadWithoutConnectionKeepsSnapshot() async {
        let service = MenuDataService()
        let tracker = MainActorNetworkTracker()
        tracker.activeConnection = nil
        service.sitemaps = [makeSitemap(name: "a", label: "A")]
        service.uiTiles = [makeUITile()]
        service.uiPages = [makeUIPage()]
        await service.reload(networkTracker: tracker)
        #expect(service.sitemaps.map(\.name) == ["a"])
        #expect(service.uiTiles.count == 1)
        #expect(service.uiPages.count == 1)
        #expect(service.isLoading == false)
    }

    @Test("clearAndReload without an active connection keeps the current snapshot")
    func clearAndReloadWithoutConnectionKeepsSnapshot() {
        let service = MenuDataService()
        let tracker = MainActorNetworkTracker()
        tracker.activeConnection = nil
        service.sitemaps = [makeSitemap(name: "a", label: "A")]
        service.uiTiles = [makeUITile()]
        service.uiPages = [makeUIPage()]
        service.clearAndReload(networkTracker: tracker)
        #expect(service.sitemaps.map(\.name) == ["a"])
        #expect(service.uiTiles.count == 1)
        #expect(service.uiPages.count == 1)
    }

    private func connectionState(_ url: String?, _ status: NetworkStatus = .connected) -> NetworkState {
        let connection = url.map {
            ConnectionInfo(configuration: ConnectionConfiguration(url: $0, username: "", password: "", supportsNotifications: false, priority: 0), version: 8)
        }
        return NetworkState(activeConnection: connection, status: status, nextRetryDate: nil, isNetworkAvailable: true)
    }

    @Test("fetches once per connection, not on every state the tracker reports")
    func fetchesOncePerConnection() {
        // A tracker with no connection, so the service starts no fetch of its own.
        let service = MenuDataService(networkTracker: NetworkTracker())
        let local = "http://192.168.2.10:8080"
        // What a launch reports: found while connecting, connected, then the path monitor again.
        let fetched = [
            connectionState(local, .connecting), connectionState(local), connectionState(local)
        ].map { service.connectionToFetch(for: $0)?.configuration.url }
        #expect(fetched == [local, nil, nil])
        #expect(service.isConnected)
        // Another connection fetches.
        #expect(service.connectionToFetch(for: connectionState("https://myopenhab.org"))?.configuration.url == "https://myopenhab.org")
    }

    @Test("fetches again after a connection loss and after a home switch")
    func fetchesAgainAfterLossAndHomeSwitch() {
        let service = MenuDataService(networkTracker: NetworkTracker())
        let local = "http://192.168.2.10:8080"
        _ = service.connectionToFetch(for: connectionState(local))
        #expect(service.connectionToFetch(for: connectionState(nil, .connecting)) == nil)
        #expect(!service.isConnected)
        #expect(service.connectionToFetch(for: connectionState(local))?.configuration.url == local)

        // A home on the same server still gets its own menu.
        service.clearForHomeSwitch()
        #expect(service.connectionToFetch(for: connectionState(local))?.configuration.url == local)
    }

    @Test("clearForHomeSwitch empties collections")
    func clearForHomeSwitchResetsAll() {
        let service = MenuDataService()
        service.sitemaps = [makeSitemap(name: "a", label: "A")]
        service.clearForHomeSwitch()
        #expect(service.sitemaps.isEmpty)
        #expect(service.uiTiles.isEmpty)
        #expect(service.uiPages.isEmpty)
    }

    // MARK: - Refused sign-in

    /// Pages, sitemaps and tiles alike: the server no longer shows them to this user, e.g. after
    /// the credentials were removed.
    @Test("a refused sign-in empties the part and says so, until it arrives again", arguments: [MenuDataService.Part.pages, .sitemaps, .tiles])
    func refusedSignInEmptiesPart(part: MenuDataService.Part) {
        let service = MenuDataService(networkTracker: NetworkTracker())
        service.uiPages = [makeUIPage()]
        service.sitemaps = [makeSitemap(name: "a", label: "A")]
        service.uiTiles = [makeUITile()]
        #expect(!service.isSignInRefused(for: part))

        service.failed(part, with: OpenAPIServiceError.unAuthorized)
        #expect(service.isSignInRefused(for: part))
        #expect(service.signInRefusedParts == [part], "The other parts are not refused")
        #expect(service.uiPages.isEmpty == (part == .pages))
        #expect(service.sitemaps.isEmpty == (part == .sitemaps))
        #expect(service.uiTiles.isEmpty == (part == .tiles))

        service.loaded(part)
        #expect(!service.isSignInRefused(for: part))
    }

    @Test("another failure keeps the part and is no refused sign-in, and neither is a new home")
    func otherFailureIsNoRefusedSignIn() {
        let service = MenuDataService(networkTracker: NetworkTracker())
        service.uiPages = [makeUIPage()]

        service.failed(.pages, with: URLError(.timedOut))
        #expect(service.uiPages.count == 1)
        #expect(!service.isSignInRefused(for: .pages))

        service.failed(.pages, with: OpenAPIServiceError.unAuthorized)
        service.failed(.pages, with: URLError(.timedOut))
        #expect(!service.isSignInRefused(for: .pages))

        service.failed(.sitemaps, with: OpenAPIServiceError.unAuthorized)
        service.clearForHomeSwitch()
        #expect(service.signInRefusedParts.isEmpty)
    }

    @Test("a refused sign-in keeps what is known of the server")
    func refusedSignInKeepsServer() {
        let service = MenuDataService(networkTracker: NetworkTracker())
        let server = MainUIServer(version: OpenHABVersion(major: 5, minor: 2), endpoints: ["items"])
        service.server = server

        service.failed(.server, with: OpenAPIServiceError.unAuthorized)
        #expect(service.server == server)
    }

    // MARK: - Source

    @Test("loads every part of the menu from the source it is pinned to, without a connection")
    func loadsFromPinnedSource() async {
        let source = StubSource()
        source.pages = [makeUIPage()]
        source.sitemaps = [makeSitemap(name: "b", label: "B"), makeSitemap(name: "a", label: "A")]
        let service = MenuDataService(networkTracker: NetworkTracker())

        service.pin(source)
        await service.reload()

        #expect(service.server == source.fetchServer())
        #expect(service.uiPages.map(\.uid) == ["page1"])
        #expect(service.uiTiles.map(\.name) == ["Tile"])
        #expect(Set(service.sitemaps.map(\.name)) == ["a", "b"])
        #expect(!service.isLoading)
    }

    /// The way of a real server: the source throws, and the service decides what that means.
    @Test("a source that refuses the sign-in empties the pages and says so")
    func sourceRefusesSignIn() async {
        let source = StubSource()
        source.pages = [makeUIPage()]
        let service = MenuDataService(networkTracker: NetworkTracker())
        service.pin(source)
        await service.reload()
        #expect(service.uiPages.count == 1)

        source.refusesSignIn = true
        await service.reload()
        #expect(service.uiPages.isEmpty)
        #expect(service.signInRefusedParts == [.pages])

        source.refusesSignIn = false
        await service.reload()
        #expect(service.uiPages.count == 1)
        #expect(!service.isSignInRefused(for: .pages))
    }

    @Test("a pinned source fills the menu again after a home switch and a reset")
    func pinnedSourceRefillsAfterReset() async {
        let source = StubSource()
        source.pages = [makeUIPage()]
        let service = MenuDataService(networkTracker: NetworkTracker())
        service.pin(source)
        await service.reload()

        service.clearForHomeSwitch()
        #expect(service.uiPages.isEmpty)
        await service.reload()
        #expect(service.uiPages.count == 1)

        service.clearAndReload()
        await service.reload()
        #expect(service.uiPages.count == 1)
    }

    // MARK: - Helpers

    private func makeSitemap(name: String, label: String) -> OpenHABSitemap {
        OpenHABSitemap(name: name, icon: "", label: label, link: "", page: nil)
    }

    private func makeUITile() -> OpenHABUiTile {
        OpenHABUiTile(name: "Tile", url: "/ui/tile", imageUrl: "")
    }

    private func makeUIPage() -> OpenHABUIPage {
        OpenHABUIPage(uid: "page1", label: "Page", icon: "", order: 0, url: "/ui/page1")
    }
}
