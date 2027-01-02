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

@testable import openHAB
import OpenHABCore
import Testing

/// A server can take a command without sending an event for the change. The page is fetched then.
@MainActor
struct MissingEventAfterCommandTests {
    private final class Fetches {
        var total = 0
    }

    private let itemName = "test_dimmer"
    private let helper = SliderOverrideSyncTests()

    @Test("Without an event the page is refreshed before the sent value is dropped")
    func refreshesWithoutEvent() async throws {
        let (viewModel, fetches) = try await makeViewModel(fetchedState: "57")
        viewModel.setSliderOverrideValue(57, for: itemName)

        succeedCommand(in: viewModel)

        try await helper.waitUntil { viewModel.sliderOverrideValue(for: itemName) == nil }
        #expect(helper.sliderInput(in: viewModel)?.serverValue == 57)
        #expect(fetches.total == 1)
    }

    @Test("With an event for every widget the page isn't fetched")
    func staysWithEvent() async throws {
        let (viewModel, fetches) = try await makeViewModel(fetchedState: "20")

        succeedCommand(in: viewModel) {
            viewModel.applySseWidgetEvent(event(state: "57"))
        }

        try await helper.waitUntil { viewModel.commandStates.isEmpty }
        #expect(helper.sliderInput(in: viewModel)?.serverValue == 57)
        #expect(fetches.total == 0)
    }

    @Test("An event for another widget with the same item is not enough")
    func refreshesForTheWidgetLeftOut() async throws {
        let (viewModel, fetches) = try await makeViewModel(fetchedState: "57", widgetIDs: ["00", "01"])

        succeedCommand(in: viewModel) {
            viewModel.applySseWidgetEvent(event(state: "57"))
        }

        try await helper.waitUntil { viewModel.commandStates.isEmpty }
        #expect(fetches.total == 1)
    }

    @Test("An event during the refresh wins over the older page")
    func keepsEventDuringRefresh() async throws {
        let (viewModel, _) = try await makeViewModel(fetchedState: "20")
        let olderPage = page(state: "20", widgetIDs: ["00"])
        viewModel.fetchPageForTesting = { [weak viewModel] in
            viewModel?.applySseWidgetEvent(event(state: "57"))
            return olderPage
        }

        await viewModel.refreshPage()

        #expect(helper.sliderInput(in: viewModel)?.serverValue == 57)
    }

    @Test("A page that doesn't follow events isn't refreshed")
    func leavesLongPollingAlone() async throws {
        let (viewModel, fetches) = try await makeViewModel(fetchedState: "57")
        viewModel.sseStreamTask = nil

        await viewModel.refreshPage()

        #expect(fetches.total == 0)
    }

    private func makeViewModel(fetchedState: String, widgetIDs: [String] = ["00"]) async throws -> (SitemapPageViewModel, Fetches) {
        let widgets = widgetIDs.map { helper.makeSliderWidget(widgetID: $0, itemName: itemName, itemState: "20", step: 1) }
        let viewModel = SitemapPageViewModel(widgets: widgets)
        try await helper.waitUntil { helper.sliderInput(in: viewModel)?.serverValue == 20 }
        let fetches = Fetches()
        let fetchedPage = page(state: fetchedState, widgetIDs: widgetIDs)
        viewModel.sseStreamTask = Task {}
        viewModel.fetchPageForTesting = {
            fetches.total += 1
            return fetchedPage
        }
        return (viewModel, fetches)
    }

    /// What `sendCommandNow` does around the request, which needs a server.
    private func succeedCommand(in viewModel: SitemapPageViewModel, during request: () -> Void = {}) {
        let version = viewModel.nextCommandVersion(for: itemName)
        viewModel.commandWillBeSent(to: itemName)
        request()
        viewModel.handleCommandSuccess(for: itemName, version: version)
    }

    private func page(state: String, widgetIDs: [String]) -> OpenHABPage {
        OpenHABPage(
            pageId: "page",
            title: "Page",
            link: "",
            leaf: false,
            widgets: widgetIDs.map { helper.makeSliderWidget(widgetID: $0, itemName: itemName, itemState: state, step: 1) },
            icon: ""
        )
    }

    private func event(state: String) -> OpenHABSitemapWidgetEvent {
        let item = helper.makeSliderWidget(widgetID: "00", itemName: itemName, itemState: state, step: 1).item
        return OpenHABSitemapWidgetEvent(widgetId: "00", visibility: true, state: state, enrichedItem: item)
    }
}
