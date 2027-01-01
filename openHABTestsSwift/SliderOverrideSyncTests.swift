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

@testable import openHAB
import OpenHABCore
import Testing

@MainActor
struct SliderOverrideSyncTests {
    @Test
    func clearsSliderOverrideWhenServerCatchesUp() {
        let viewModel = SitemapPageViewModel(pageUrl: "", title: "Preview", pageId: "", widgets: [])
        let itemName = "test_LEDLight_Brightness"
        viewModel.setSliderOverrideValue(86, for: itemName)

        let widget = makeSliderWidget(widgetID: "00", itemName: itemName, itemState: "86.0", step: 1.0)
        let cleared = viewModel.syncSliderOverridesWithServerState(for: [widget])

        #expect(cleared == 1)
        #expect(viewModel.sliderOverrideValue(for: itemName) == nil)
    }

    @Test
    func keepsSliderOverrideWhenServerHasNotCaughtUp() {
        let viewModel = SitemapPageViewModel(pageUrl: "", title: "Preview", pageId: "", widgets: [])
        let itemName = "test_LEDLight_Brightness"
        viewModel.setSliderOverrideValue(86, for: itemName)

        let widget = makeSliderWidget(widgetID: "00", itemName: itemName, itemState: "79.0", step: 1.0)
        let cleared = viewModel.syncSliderOverridesWithServerState(for: [widget])

        #expect(cleared == 0)
        #expect(viewModel.sliderOverrideValue(for: itemName) == 86)
    }

    /// The rows are rebuilt in the background. Clearing the override before that is done shows
    /// the old server value in between, so the thumb jumps back.
    @Test
    func keepsShowingTheSentValueUntilTheRowHasTheServerValue() async throws {
        let itemName = "test_LEDLight_Brightness"
        let widget = makeSliderWidget(widgetID: "00", itemName: itemName, itemState: "20", step: 1.0)
        let viewModel = SitemapPageViewModel(pageUrl: "", title: "Preview", pageId: "", widgets: [widget])
        try await waitUntil { sliderInput(in: viewModel)?.serverValue == 20 }
        viewModel.setSliderOverrideValue(57, for: itemName)

        let item = makeSliderWidget(widgetID: "00", itemName: itemName, itemState: "57", step: 1.0).item
        viewModel.applySseWidgetEvent(OpenHABSitemapWidgetEvent(widgetId: "00", visibility: true, state: "57", enrichedItem: item))

        #expect(sliderInput(in: viewModel)?.serverValue == 20, "The row is not rebuilt yet")
        #expect(viewModel.sliderOverrideValue(for: itemName) == 57)
        try await waitUntil { viewModel.sliderOverrideValue(for: itemName) == nil }
        #expect(sliderInput(in: viewModel)?.serverValue == 57)
    }
}

extension SliderOverrideSyncTests {
    func sliderInput(in viewModel: SitemapPageViewModel) -> SliderRowInput? {
        viewModel.rowInputs.lazy.compactMap { rowInput in
            if case let .slider(_, input) = rowInput {
                input
            } else {
                nil
            }
        }.first
    }

    func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }

    func makeSliderWidget(widgetID: String, itemName: String, itemState: String, step: Double) -> OpenHABWidget {
        let widget = OpenHABWidget()
        widget.widgetId = widgetID
        widget.type = .slider
        widget.step = step
        widget.item = OpenHABItem(
            name: itemName,
            type: "Dimmer",
            state: itemState,
            link: "",
            label: nil,
            groupType: nil,
            stateDescription: nil,
            commandDescription: nil,
            members: [],
            category: nil,
            options: nil
        )
        return widget
    }
}
