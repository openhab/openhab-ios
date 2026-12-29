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
@testable import OpenHABCore
import Testing

struct ItemEventStreamTrackedItemsTests {
    @Test("Items of a home are only asked for on a connection made for that home")
    func homeItemsOnHomeConnection() async {
        let stream = ItemEventStream()
        let home = UUID()
        await stream.setItems(["AussenShellyHT_temperature"], for: "widget", homeId: home)

        #expect(await stream.trackedItems(onHome: home) == ["AussenShellyHT_temperature"])
        #expect(await stream.trackedItems(onHome: UUID()).isEmpty)
        #expect(await stream.trackedItems(onHome: nil).isEmpty)
    }

    @Test("Items without a home are asked for on any connection, alongside a home's own")
    func itemsWithoutHome() async {
        let stream = ItemEventStream()
        let home = UUID()
        await stream.setItems(["NotificationItem"], for: "default")
        await stream.setItems(["AussenShellyHT_temperature"], for: "widget", homeId: home)

        #expect(await stream.trackedItems(onHome: UUID()) == ["NotificationItem"])
        #expect(await stream.trackedItems(onHome: home) == ["NotificationItem", "AussenShellyHT_temperature"])
    }
}
