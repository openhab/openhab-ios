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
struct CommandConfirmationRowInputTests {
    /// The two ways to build row inputs, from the widget and from its snapshot.
    enum Source: CaseIterable {
        case widget, snapshot
    }

    @Test(arguments: Source.allCases)
    func gridButtonsKeepTheirOwnMessage(source: Source) {
        let asking = makeWidget(id: "asking", type: .button)
        asking.command = "ON"
        asking.releaseCommand = "OFF"
        asking.commandConfirmMessage = "Sure?"
        let plain = makeWidget(id: "plain", type: .button)
        plain.command = "ON"
        plain.releaseCommand = "OFF"
        let grid = makeWidget(id: "grid", type: .buttongrid)
        grid.widgets = [asking, plain]

        guard case let .buttonGrid(_, input) = map(grid, source: source) else {
            Issue.record("Expected a button grid")
            return
        }
        #expect(input.buttons.map(\.commandConfirmMessage) == ["Sure?", nil])
        #expect(input.buttons.map(\.isPressReleaseBlocked) == [true, false])
    }

    @Test(arguments: Source.allCases)
    func sliderWithMessageSendsOnlyOnRelease(source: Source) {
        let slider = makeWidget(id: "slider", type: .slider)
        slider.releaseOnly = false
        #expect(sliderInput(slider, source: source)?.sendsUpdatesDuringMove(realTimeSliders: true) == true)
        slider.commandConfirmMessage = "Sure?"
        #expect(sliderInput(slider, source: source)?.sendsUpdatesDuringMove(realTimeSliders: true) == false)
    }

    @Test
    func changedMessageRebuildsTheRow() {
        let widget = makeWidget(id: "switch", type: .switchWidget)
        let before = WidgetRenderKey.from(widget: widget)
        widget.commandConfirmMessage = "Sure?"
        #expect(WidgetRenderKey.from(widget: widget) != before)
        #expect(WidgetRenderKey.from(snapshot: WidgetMappingSnapshot(widget: widget)) == WidgetRenderKey.from(widget: widget))
    }

    private func makeWidget(id: String, type: OpenHABWidget.WidgetType) -> OpenHABWidget {
        let widget = OpenHABWidget()
        widget.widgetId = id
        widget.type = type
        return widget
    }

    private func map(_ widget: OpenHABWidget, source: Source) -> SitemapRowInput {
        let rowID = RowID(pageKey: "page", widgetId: widget.widgetId, occurrence: 1)
        return switch source {
        case .widget: SitemapRowInputMapper.map(widget: widget, rowID: rowID)
        case .snapshot: SitemapRowInputMapper.map(snapshot: WidgetMappingSnapshot(widget: widget), rowID: rowID)
        }
    }

    private func sliderInput(_ widget: OpenHABWidget, source: Source) -> SliderRowInput? {
        guard case let .slider(_, input) = map(widget, source: source) else { return nil }
        return input
    }
}
