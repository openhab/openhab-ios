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

/// A page whose view went away must not stay alive and keep loading next to the page shown.
@MainActor
struct SitemapPageViewModelLifecycleTests {
    @Test("A page following its sitemap's events is freed once nothing shows it")
    func freedWhileFollowingEvents() async throws {
        weak var released: SitemapPageViewModel?
        do {
            let vm = SitemapPageViewModel(widgets: [])
            released = vm
            vm.markAppeared()
            await vm.startSSE(sitemap: "home", pageId: "home")
            // The consumer is a main-actor task queued by startSSE. Suspending here lets it run
            // into its event loop before the page is released: released earlier, any consumer
            // finds the page gone, holding it or not.
            try await Task.sleep(for: .milliseconds(100))
        }

        try await waitUntilReleased { released }
    }

    @Test("A page off screen doesn't start loading")
    func offScreenPageStaysStopped() {
        let vm = SitemapPageViewModel(widgets: [])
        vm.markAppeared()
        vm.markDisappeared()
        vm.error = SitemapPageError.noData

        vm.startPageHandling(forceRestart: true, reason: "connection-changed")

        #expect(vm.isOffScreen)
        #expect(vm.error != nil)
    }

    @Test("A page that went off screen while its run set up SSE doesn't follow the events")
    func offScreenPageDoesNotFollowEvents() async {
        let vm = SitemapPageViewModel(widgets: [])
        vm.markAppeared()
        vm.markDisappeared()

        await vm.startSSE(sitemap: "home", pageId: "home")

        #expect(vm.sseStreamTask == nil)
    }

    @Test("A page off screen makes no request when the connection changes")
    func offScreenPageIgnoresConnectionChange() async throws {
        let vm = SitemapPageViewModel(widgets: [])
        let myHome = try home(local: "http://home.local")
        vm.applyHomePreferences(myHome)
        vm.markAppeared()
        vm.markDisappeared()

        vm.handleActiveConnectionChange(ConnectionInfo(
            configuration: ConnectionConfiguration(url: "https://home.remote", username: "", password: "", priority: 1),
            version: 3,
            homeId: myHome.id
        ))
        // Gives a task the change might have started the time to run.
        try await Task.sleep(for: .milliseconds(100))

        #expect(vm.openHABRootUrl == nil)
        #expect(vm.openAPIService == nil)
    }

    @Test("A page that appears again loads")
    func pageLoadsWhenItAppearsAgain() {
        let vm = SitemapPageViewModel(widgets: [])
        vm.markAppeared()
        vm.markDisappeared()
        vm.error = SitemapPageError.noData

        vm.markAppeared()
        vm.startPageHandling()

        #expect(!vm.isOffScreen)
        #expect(vm.error == nil)
    }

    private func waitUntilReleased(_ object: () -> AnyObject?) async throws {
        for _ in 0 ..< 100 where object() != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(object() == nil)
    }

    private func home(local: String) throws -> HomePreferences {
        var prefs = try JSONDecoder().decode(HomePreferences.self, from: Data(#"{"id":"\#(UUID().uuidString)"}"#.utf8))
        prefs.demomode = false
        prefs.defaultSitemap = "home"
        prefs.localConnectionConfig.url = local
        return prefs
    }
}
