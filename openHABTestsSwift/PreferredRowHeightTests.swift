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

struct PreferredRowHeightTests {
    @Test(
        "Mapview and Webview fall back to 8 rows when the server sends no usable height",
        arguments: [OpenHABWidget.WidgetType.mapview, .webview],
        [nil, 0, -1] as [Double?]
    )
    func missingHeightFallsBackToDefault(type: OpenHABWidget.WidgetType, height: Double?) {
        let rowHeight = WidgetMappingSnapshot.preferredRowHeight(type: type, label: "Location", height: height)
        #expect(rowHeight == 44.0 * 8)
    }

    @Test("Mapview and Webview use the height set in the sitemap", arguments: [OpenHABWidget.WidgetType.mapview, .webview])
    func explicitHeightIsUsed(type: OpenHABWidget.WidgetType) {
        let rowHeight = WidgetMappingSnapshot.preferredRowHeight(type: type, label: "Location", height: 5)
        #expect(rowHeight == 44.0 * 5)
    }
}
