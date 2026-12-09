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
    func noConnectionBeforeHomeIsKnown() {
        let vm = makeViewModel()

        #expect(!vm.belongsToCurrentHome(connection("http://holiday.local", home: UUID())))
    }

    @Test("A page made during a home switch waits for its home before asking a server")
    func waitsForUnknownHome() {
        let vm = makeViewModel()

        vm.handleActiveConnectionChange(connection("http://holiday.local", home: UUID()))

        #expect(vm.isWaitingForHome)
        #expect(vm.openAPIService == nil)
    }

    @Test("Only connections made for the home are the home's, whichever server they are to")
    func onlyHomesConnections() throws {
        let vm = makeViewModel()
        let myHome = try home(sitemap: "myHome", local: "http://home.local", remote: "https://home.remote")

        vm.applyHomePreferences(myHome)

        #expect(vm.belongsToCurrentHome(connection("http://home.local", home: myHome.id)))
        #expect(vm.belongsToCurrentHome(connection("https://home.remote", home: myHome.id)))
        #expect(!vm.belongsToCurrentHome(connection("http://holiday.local", home: UUID())))
        #expect(!vm.belongsToCurrentHome(connection("http://home.local", home: nil)))
    }

    @Test("Two homes on the same server are told apart")
    func sameServerOtherHome() throws {
        let vm = makeViewModel()
        let myHome = try home(sitemap: "myHome", local: "https://myopenhab.org")
        let holiday = try home(sitemap: "holiday", local: "https://myopenhab.org")

        vm.applyHomePreferences(myHome)

        #expect(!vm.belongsToCurrentHome(connection("https://myopenhab.org", home: holiday.id)))
    }

    @Test("Home first: the previous home's connection is not used")
    func homeArrivesFirst() throws {
        let vm = makeViewModel()
        let myHome = try home(sitemap: "myHome", local: "http://home.local")
        let holiday = try home(sitemap: "holiday", local: "http://holiday.local")
        vm.applyHomePreferences(myHome)

        vm.applyHomePreferences(holiday)
        vm.handleActiveConnectionChange(connection("http://home.local", home: myHome.id))

        #expect(vm.openAPIService == nil)
        #expect(vm.defaultSitemap == "holiday")
    }

    @Test("Connection first: the new home's connection is not used for the previous home's page")
    func connectionArrivesFirst() throws {
        let vm = makeViewModel()
        let myHome = try home(sitemap: "myHome", local: "http://home.local")
        vm.applyHomePreferences(myHome)

        vm.handleActiveConnectionChange(connection("http://holiday.local", home: UUID()))

        #expect(vm.openAPIService == nil)
        #expect(vm.defaultSitemap == "myHome")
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
        #expect(vm.belongsToCurrentHome(connection("http://holiday.local", home: holiday.id)))
        #expect(!vm.belongsToCurrentHome(connection("http://home.local", home: myHome.id)))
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

        vm.applyHomePreferences(myHome)

        #expect(vm.defaultSitemap.isEmpty)
        #expect(vm.belongsToCurrentHome(connection("http://home.local", home: myHome.id)))
        #expect(!vm.belongsToCurrentHome(connection("http://holiday.local", home: UUID())))
    }

    @Test("A command without a service fails instead of showing success")
    func commandWithoutServiceFails() throws {
        let vm = makeViewModel()
        try vm.applyHomePreferences(home(sitemap: "myHome", local: "http://home.local"))

        vm.sendCommandNow(itemname: "Light", command: "ON", version: vm.nextCommandVersion(for: "Light"))

        guard case .failed = vm.commandStates["Light"] else {
            Issue.record("Expected a failed command, got \(String(describing: vm.commandStates["Light"]))")
            return
        }
    }

    @Test("A command while the page has no service waits, bound to the page's home")
    func commandWithoutServiceWaits() throws {
        let vm = makeViewModel()
        let myHome = try home(sitemap: "myHome", local: "http://home.local")
        vm.applyHomePreferences(myHome)

        vm.sendCommand(itemname: "Light", command: "ON", origin: .update)

        #expect(vm.commandStates["Light"] == .queued)
        #expect(vm.queuedCommands["Light"]?.homeId == myHome.id)
    }

    /// A root page view model that starts no observers, so only the preferences a test applies count.
    private func makeViewModel() -> SitemapPageViewModel {
        SitemapPageViewModel(widgets: [])
    }

    private func home(id: UUID = UUID(), sitemap: String, local: String, remote: String = "") throws -> HomePreferences {
        var prefs = try JSONDecoder().decode(HomePreferences.self, from: Data(#"{"id":"\#(id.uuidString)"}"#.utf8))
        prefs.demomode = false
        prefs.defaultSitemap = sitemap
        prefs.localConnectionConfig.url = local
        prefs.remoteConnectionConfig.url = remote
        prefs.disableRemoteConnection = remote.isEmpty
        return prefs
    }

    private func connection(_ url: String, home: UUID?) -> ConnectionInfo {
        ConnectionInfo(configuration: ConnectionConfiguration(url: url, username: "", password: "", priority: 0), version: 3, homeId: home)
    }
}
