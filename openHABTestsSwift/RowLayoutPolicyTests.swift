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
import SwiftUI
import Testing

struct RowLayoutPolicyTests {
    @Test
    func linkedFrameUsesFrameInsetsAndBackground() {
        let widget = makeLinkedWidget(widgetID: "frame-linked", type: .frame, label: "Frame")
        let input = mappedRowInput(widget)

        #expect(RowLayoutPolicy.rowInsets(for: input) == EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        #expect(RowLayoutPolicy.backgroundKind(for: input) == .frame)
    }

    @Test
    func linkedFrameWithoutLabelUsesCompactFrameInsets() {
        let widget = makeLinkedWidget(widgetID: "frame-linked-empty", type: .frame, label: "")
        let input = mappedRowInput(widget)

        #expect(RowLayoutPolicy.rowInsets(for: input) == EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        #expect(RowLayoutPolicy.backgroundKind(for: input) == .frame)
    }

    @Test
    func linkedNonFrameUsesRegularInsetsAndBackground() {
        let widget = makeLinkedWidget(widgetID: "text-linked", type: .text, label: "Linked Text")
        let input = mappedRowInput(widget)

        #expect(RowLayoutPolicy.rowInsets(for: input) == RowLayoutPolicy.regularInsets)
        #expect(RowLayoutPolicy.backgroundKind(for: input) == .regular)
    }

    @Test
    func sitemapGridUsesTwoColumnsOnAnyRegularWidth() {
        #expect(SitemapPresentationPolicy.columnCount(for: 300, horizontalSizeClass: .regular) == 2)
        #expect(SitemapPresentationPolicy.columnCount(for: 668, horizontalSizeClass: .regular) == 2)
        #expect(SitemapPresentationPolicy.columnCount(for: 1400, horizontalSizeClass: .compact) == 1)
    }

    @Test
    func sitemapGridCapsColumnCount() {
        #expect(SitemapPresentationPolicy.columnCount(for: 1067, horizontalSizeClass: .regular) == 2)
        #expect(SitemapPresentationPolicy.columnCount(for: 1068, horizontalSizeClass: .regular) == 3)
        #expect(SitemapPresentationPolicy.columnCount(for: 1400, horizontalSizeClass: .regular) == 3)
    }

    @Test(
        "The Maximum Columns setting caps the columns the width has room for",
        arguments: [
            (width: 1400.0, maximumColumns: 3, expected: 3),
            (width: 1400.0, maximumColumns: 2, expected: 2),
            (width: 1400.0, maximumColumns: 1, expected: 1),
            (width: 668.0, maximumColumns: 3, expected: 2),
            (width: 668.0, maximumColumns: 2, expected: 2),
            (width: 668.0, maximumColumns: 1, expected: 1)
        ]
    )
    func sitemapGridRespectsMaximumColumnsSetting(width: Double, maximumColumns: Int, expected: Int) {
        #expect(
            SitemapPresentationPolicy.columnCount(
                for: width,
                horizontalSizeClass: .regular,
                maximumColumns: maximumColumns
            ) == expected
        )
    }

    @Test
    func maximumColumnsSettingNeverAddsColumns() {
        #expect(SitemapPresentationPolicy.columnCount(for: 1400, horizontalSizeClass: .compact, maximumColumns: 3) == 1)
        // A value outside the setting's range still leaves one column.
        #expect(SitemapPresentationPolicy.columnCount(for: 1400, horizontalSizeClass: .regular, maximumColumns: 0) == 1)
    }

    @Test
    func regularGridRowsUseConsistentHeight() {
        let widget = makeLinkedWidget(widgetID: "text-linked", type: .text, label: "Linked Text")
        let input = mappedRowInput(widget)

        #expect(SitemapPresentationPolicy.cellHeight(for: input) == SitemapPresentationPolicy.regularGridCellHeight)
    }

    @Test
    func buttonGridChartAndVideoRowsUseNaturalGridHeight() {
        let buttonGridInput = mappedRowInput(makeWidget(widgetID: "buttonGrid", type: .buttongrid, label: "Buttons"))
        let chartInput = mappedRowInput(makeWidget(widgetID: "chart", type: .chart, label: "Chart"))
        let videoInput = mappedRowInput(makeWidget(widgetID: "video", type: .video, label: "Video"))

        #expect(SitemapPresentationPolicy.cellHeight(for: buttonGridInput) == nil)
        #expect(SitemapPresentationPolicy.cellHeight(for: chartInput) == nil)
        #expect(SitemapPresentationPolicy.cellHeight(for: videoInput) == nil)
    }

    @Test
    func buttonGridChartAndVideoRowsUseFullGridWidth() {
        let buttonGridInput = mappedRowInput(makeWidget(widgetID: "buttonGrid", type: .buttongrid, label: "Buttons"))
        let chartInput = mappedRowInput(makeWidget(widgetID: "chart", type: .chart, label: "Chart"))
        let videoInput = mappedRowInput(makeWidget(widgetID: "video", type: .video, label: "Video"))
        let regularInput = mappedRowInput(makeLinkedWidget(widgetID: "text-linked", type: .text, label: "Linked Text"))

        #expect(SitemapPresentationPolicy.usesFullWidthCell(for: buttonGridInput))
        #expect(SitemapPresentationPolicy.usesFullWidthCell(for: chartInput))
        #expect(SitemapPresentationPolicy.usesFullWidthCell(for: videoInput))
        #expect(!SitemapPresentationPolicy.usesFullWidthCell(for: regularInput))
    }
}

private extension RowLayoutPolicyTests {
    func makeWidget(widgetID: String, type: OpenHABWidget.WidgetType, label: String) -> OpenHABWidget {
        OpenHABWidget(
            widgetId: widgetID,
            label: label,
            icon: "text",
            type: type,
            url: nil, period: nil, minValue: nil, maxValue: nil, step: nil,
            refresh: nil, height: nil, isLeaf: nil, iconColor: nil,
            labelColor: nil, valueColor: nil, service: nil, state: nil,
            text: nil, legend: nil, inputHint: nil, encoding: nil,
            item: nil,
            linkedPage: nil,
            mappings: [],
            widgets: [],
            visibility: true,
            switchSupport: nil,
            forceAsItem: nil,
            labelSource: .sitemapDefinition,
            releaseOnly: nil
        )
    }

    func makeLinkedWidget(widgetID: String, type: OpenHABWidget.WidgetType, label: String) -> OpenHABWidget {
        OpenHABWidget(
            widgetId: widgetID,
            label: label,
            icon: "text",
            type: type,
            url: nil, period: nil, minValue: nil, maxValue: nil, step: nil,
            refresh: nil, height: nil, isLeaf: nil, iconColor: nil,
            labelColor: nil, valueColor: nil, service: nil, state: nil,
            text: nil, legend: nil, inputHint: nil, encoding: nil,
            item: nil,
            linkedPage: OpenHABPage(
                pageId: "linked",
                title: "Linked",
                link: "https://example.invalid/linked",
                leaf: false,
                widgets: [],
                icon: ""
            ),
            mappings: [],
            widgets: [],
            visibility: true,
            switchSupport: nil,
            forceAsItem: nil,
            labelSource: .sitemapDefinition,
            releaseOnly: nil
        )
    }

    func mappedRowInput(_ widget: OpenHABWidget) -> SitemapRowInput {
        SitemapRowInputMapper.map(
            widget: widget,
            rowID: RowID(pageKey: "test", widgetId: widget.widgetId, occurrence: 1)
        )
    }
}
