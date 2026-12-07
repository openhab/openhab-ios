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
    @Test("No server is the home's while the home isn't known yet")
    func noServerBeforeHomeIsKnown() {
        let vm = makeViewModel()

        #expect(!vm.belongsToCurrentHome(connection("http://holiday.local")))
    }

    @Test("A page made during a home switch waits for its home before asking a server")
    func waitsForUnknownHome() {
        let vm = makeViewModel()

        vm.handleActiveConnectionChange(connection("http://holiday.local"))

        #expect(vm.isWaitingForHome)
        #expect(vm.openAPIService == nil)
    }

    @Test("Only the home's local and remote servers are the home's")
    func onlyHomesServers() throws {
        let vm = makeViewModel()

        try vm.applyHomePreferences(home(sitemap: "myHome", local: "http://home.local", remote: "https://home.remote"))

        #expect(vm.belongsToCurrentHome(connection("http://home.local")))
        #expect(vm.belongsToCurrentHome(connection("https://home.remote")))
        #expect(!vm.belongsToCurrentHome(connection("http://holiday.local")))
    }

    @Test("A home switch takes the new home's sitemap and drops the old home's page")
    func homeSwitchTakesNewSitemap() throws {
        let vm = makeViewModel()
        try vm.applyHomePreferences(home(sitemap: "myHome", local: "http://home.local"))
        vm.pageId = "subpage"

        try vm.applyHomePreferences(home(sitemap: "holiday", local: "http://holiday.local"))

        #expect(vm.defaultSitemap == "holiday")
        #expect(vm.pageId.isEmpty)
        #expect(vm.currentPage == nil)
        #expect(vm.belongsToCurrentHome(connection("http://holiday.local")))
        #expect(!vm.belongsToCurrentHome(connection("http://home.local")))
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

        try vm.applyHomePreferences(home(sitemap: "other", local: "http://home.local"))

        #expect(vm.defaultSitemap.isEmpty)
        #expect(vm.belongsToCurrentHome(connection("http://home.local")))
        #expect(!vm.belongsToCurrentHome(connection("http://holiday.local")))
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

    private func connection(_ url: String) -> ConnectionInfo {
        ConnectionInfo(configuration: ConnectionConfiguration(url: url, username: "", password: "", priority: 0), version: 3)
    }
}
