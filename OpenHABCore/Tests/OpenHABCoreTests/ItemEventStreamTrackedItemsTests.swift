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

@testable import OpenHABCore
import Testing

struct ItemEventStreamTrackedItemsTests {
    @Test("Items of a home are only asked for on that home's servers")
    func homeItemsOnHomeServers() async {
        let stream = ItemEventStream()
        await stream.setItems(["AussenShellyHT_temperature"], for: "widget", serverURLs: ["http://192.168.2.10:8080", "https://home.example"])

        #expect(await stream.trackedItems(on: "http://192.168.2.10:8080") == ["AussenShellyHT_temperature"])
        #expect(await stream.trackedItems(on: "https://home.example") == ["AussenShellyHT_temperature"])
        #expect(await stream.trackedItems(on: "https://192.168.3.10:8443").isEmpty)
        #expect(await stream.trackedItems(on: nil).isEmpty)
    }

    @Test("Items without servers are asked for on any server, alongside a home's own")
    func itemsWithoutServers() async {
        let stream = ItemEventStream()
        await stream.setItems(["NotificationItem"], for: "default")
        await stream.setItems(["AussenShellyHT_temperature"], for: "widget", serverURLs: ["http://192.168.2.10:8080"])

        #expect(await stream.trackedItems(on: "https://192.168.3.10:8443") == ["NotificationItem"])
        #expect(await stream.trackedItems(on: "http://192.168.2.10:8080") == ["NotificationItem", "AussenShellyHT_temperature"])
    }
}
