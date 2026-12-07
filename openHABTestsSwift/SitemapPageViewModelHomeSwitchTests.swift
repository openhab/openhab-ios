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

/// During a home switch the new home's preferences and its connection arrive one after the
/// other. The page must never ask one home's server for the other home's sitemap.
@MainActor
struct SitemapPageViewModelHomeSwitchTests {
    @Test("No connection is the home's while the home isn't known yet")
    func noConnectionBeforeHomeIsKnown() throws {
        let vm = makeViewModel()

        try #expect(!vm.belongsToCurrentHome(local(of: home(sitemap: "holiday", local: "http://holiday.local"))))
    }

    @Test("A page made during a home switch waits for its home before asking a server")
    func waitsForUnknownHome() throws {
        let vm = makeViewModel()

        try vm.handleActiveConnectionChange(local(of: home(sitemap: "holiday", local: "http://holiday.local")))

        #expect(vm.isWaitingForHome)
        #expect(vm.isWaitingForHomeConnection)
        #expect(vm.openAPIService == nil)
    }

    @Test("Only the home's local and remote connections are the home's")
    func onlyHomesConnections() throws {
        let vm = makeViewModel()
        let myHome = try home(sitemap: "myHome", local: "http://home.local", remote: "https://home.remote")
        let holiday = try home(sitemap: "holiday", local: "http://holiday.local")

        vm.applyHomePreferences(myHome)

        #expect(vm.belongsToCurrentHome(local(of: myHome)))
        #expect(vm.belongsToCurrentHome(remote(of: myHome)))
        #expect(!vm.belongsToCurrentHome(local(of: holiday)))
    }

    @Test("Another home's connection to the same URL with another account isn't the home's")
    func sameURLOtherAccount() throws {
        let vm = makeViewModel()
        let myHome = try home(sitemap: "myHome", local: "http://home.local", remote: "https://myopenhab.org", account: "me@example.com")
        let holiday = try home(sitemap: "holiday", local: "http://holiday.local", remote: "https://myopenhab.org", account: "holiday@example.com")

        vm.applyHomePreferences(holiday)

        #expect(vm.belongsToCurrentHome(remote(of: holiday)))
        #expect(!vm.belongsToCurrentHome(remote(of: myHome)))
    }

    @Test("A page waiting for its home's connection restarts when it arrives on the same URL")
    func waitsForConnectionOnSameURL() async throws {
        let vm = makeViewModel()
        let id = UUID()
        let before = try home(id: id, sitemap: "myHome", local: "http://home.local", account: "old")
        let after = try home(id: id, sitemap: "myHome", local: "http://home.local", account: "new")
        vm.applyHomePreferences(after)
        vm.openHABRootUrl = "http://home.local"

        vm.handleActiveConnectionChange(local(of: before))
        #expect(vm.isWaitingForHomeConnection)
        #expect(vm.openAPIService == nil)

        // The new credentials' connection has the URL of the one waited out: an unchanged URL
        // must not keep the page waiting.
        vm.handleActiveConnectionChange(local(of: after))
        for _ in 0 ..< 100 where vm.openAPIService == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(vm.openAPIService != nil)
        // The service is the new connection's, not one kept from the connection it waited out.
        #expect(vm.serviceConfiguration == after.localConnectionConfig)
    }

    @Test("A home switch takes the new home's sitemap and drops the old home's page")
    func homeSwitchTakesNewSitemap() throws {
        let vm = makeViewModel()
        let myHome = try home(sitemap: "myHome", local: "http://home.local")
        let holiday = try home(sitemap: "holiday", local: "http://holiday.local")
        vm.applyHomePreferences(myHome)
        vm.pageId = "subpage"

        vm.applyHomePreferences(holiday)

        #expect(vm.defaultSitemap == "holiday")
        #expect(vm.pageId.isEmpty)
        #expect(vm.currentPage == nil)
        #expect(vm.belongsToCurrentHome(local(of: holiday)))
        #expect(!vm.belongsToCurrentHome(local(of: myHome)))
    }

    @Test("A home switch to a home without a sitemap leaves it to discovery")
    func homeSwitchWithoutSitemap() throws {
        let vm = makeViewModel()
        try vm.applyHomePreferences(home(sitemap: "myHome", local: "http://home.local"))

        try vm.applyHomePreferences(home(sitemap: "", local: "http://holiday.local"))

        #expect(vm.defaultSitemap.isEmpty)
    }

    @Test("A write to the same home without a sitemap keeps the current one")
    func sameHomeKeepsSitemap() throws {
        let vm = makeViewModel()
        let id = UUID()
        try vm.applyHomePreferences(home(id: id, sitemap: "myHome", local: "http://home.local"))

        try vm.applyHomePreferences(home(id: id, sitemap: "", local: "http://home.local"))

        #expect(vm.defaultSitemap == "myHome")
    }

    @Test("A linked page keeps its sitemap when the home's preferences arrive")
    func linkedPageKeepsSitemap() throws {
        let vm = SitemapPageViewModel(pageUrl: "http://home.local/rest/sitemaps/myHome/0001", title: "Linked", widgets: [])
        let myHome = try home(sitemap: "other", local: "http://home.local")
        let holiday = try home(sitemap: "holiday", local: "http://holiday.local")

        vm.applyHomePreferences(myHome)

        #expect(vm.defaultSitemap.isEmpty)
        #expect(vm.belongsToCurrentHome(local(of: myHome)))
        #expect(!vm.belongsToCurrentHome(local(of: holiday)))
    }

    @Test("A linked page of the previous home never restarts on the next home's connection")
    func linkedPageStaysWithItsHome() throws {
        let vm = SitemapPageViewModel(pageUrl: "http://home.local/rest/sitemaps/myHome/0001", title: "Linked", widgets: [])
        let myHome = try home(sitemap: "myHome", local: "http://home.local")
        let holiday = try home(sitemap: "holiday", local: "http://holiday.local")
        vm.applyHomePreferences(myHome)

        vm.applyHomePreferences(holiday)
        vm.handleActiveConnectionChange(local(of: holiday))
        vm.startPageHandling(forceRestart: true, reason: "test")

        #expect(vm.hasLeftHome)
        #expect(!vm.belongsToCurrentHome(local(of: holiday)))
        #expect(!vm.belongsToCurrentHome(local(of: myHome)))
        #expect(vm.openAPIService == nil)
    }

    @Test("A linked page stays stopped when its home becomes active again")
    func linkedPageStaysStoppedOnReturn() throws {
        let vm = SitemapPageViewModel(pageUrl: "http://home.local/rest/sitemaps/myHome/0001", title: "Linked", widgets: [])
        let myHome = try home(sitemap: "myHome", local: "http://home.local")
        let holiday = try home(sitemap: "holiday", local: "http://holiday.local")
        vm.applyHomePreferences(myHome)
        vm.applyHomePreferences(holiday)

        vm.applyHomePreferences(myHome)
        vm.handleActiveConnectionChange(local(of: myHome))

        #expect(vm.hasLeftHome)
        #expect(vm.openAPIService == nil)
    }

    @Test("A command queued while the previous home was offline is dropped on a home switch")
    func queuedCommandDroppedOnHomeSwitch() throws {
        let vm = makeViewModel()
        try vm.applyHomePreferences(home(sitemap: "myHome", local: "http://home.local"))
        vm.sendCommand(itemname: "Light", command: "ON", origin: .command)
        #expect(vm.queuedCommands["Light"] != nil)

        try vm.applyHomePreferences(home(sitemap: "holiday", local: "http://holiday.local"))

        #expect(vm.queuedCommands.isEmpty)
        #expect(vm.commandStates["Light"] == nil)
    }

    @Test("A command of the previous home's page isn't sent once the next home is the page's")
    func commandOfPreviousHomeNotSent() throws {
        let vm = makeViewModel()
        let myHome = try home(sitemap: "myHome", local: "http://home.local")
        vm.applyHomePreferences(myHome)
        try vm.applyHomePreferences(home(sitemap: "holiday", local: "http://holiday.local"))

        vm.sendCommandNow(itemname: "Light", command: "ON", version: vm.nextCommandVersion(for: "Light"), homeId: myHome.id)

        #expect(vm.commandStates["Light"] == nil)
    }

    @Test("An in-place edit of the home's credentials restarts the page on screen")
    func editedCredentialsRestartVisiblePage() async throws {
        let vm = makeViewModel()
        let id = UUID()
        let before = try home(id: id, sitemap: "myHome", local: "http://home.local", account: "old")
        let after = try home(id: id, sitemap: "myHome", local: "http://home.local", account: "new")
        vm.applyHomePreferences(before)
        vm.handleActiveConnectionChange(local(of: before))
        for _ in 0 ..< 100 where vm.serviceConfiguration == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(vm.serviceConfiguration == before.localConnectionConfig)
        vm.markAppeared()

        vm.applyHomePreferences(after)
        // The new credentials' connection has the same URL: it is a change all the same.
        vm.handleActiveConnectionChange(local(of: after))
        for _ in 0 ..< 100 where vm.serviceConfiguration != after.localConnectionConfig {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(vm.serviceConfiguration == after.localConnectionConfig)
    }

    @Test("A command without a service fails instead of showing success")
    func commandWithoutServiceFails() throws {
        let vm = makeViewModel()
        let myHome = try home(sitemap: "myHome", local: "http://home.local")
        vm.applyHomePreferences(myHome)

        vm.sendCommandNow(itemname: "Light", command: "ON", version: vm.nextCommandVersion(for: "Light"), homeId: myHome.id)

        guard case .failed = vm.commandStates["Light"] else {
            Issue.record("Expected a failed command, got \(String(describing: vm.commandStates["Light"]))")
            return
        }
    }

    /// A root page view model that starts no observers, so only the preferences a test applies count.
    private func makeViewModel() -> SitemapPageViewModel {
        SitemapPageViewModel(widgets: [])
    }

    private func home(id: UUID = UUID(),
                      sitemap: String,
                      local: String,
                      remote: String = "",
                      account: String = "") throws -> HomePreferences {
        var prefs = try JSONDecoder().decode(HomePreferences.self, from: Data(#"{"id":"\#(id.uuidString)"}"#.utf8))
        prefs.demomode = false
        prefs.defaultSitemap = sitemap
        prefs.localConnectionConfig.url = local
        prefs.localConnectionConfig.username = account
        prefs.remoteConnectionConfig.url = remote
        prefs.remoteConnectionConfig.username = account
        prefs.disableRemoteConnection = remote.isEmpty
        return prefs
    }

    /// The connections the network tracker makes for a home: it tracks the home's own configurations.
    private func local(of home: HomePreferences) -> ConnectionInfo {
        ConnectionInfo(configuration: home.localConnectionConfig, version: 3)
    }

    private func remote(of home: HomePreferences) -> ConnectionInfo {
        ConnectionInfo(configuration: home.remoteConnectionConfig, version: 3)
    }
}
