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
    private let local = ConnectionConfiguration(url: "http://192.168.2.10:8080", username: "", password: "", priority: 0)
    private let cloud = ConnectionConfiguration(url: "https://myopenhab.org", username: "me@example.com", password: "", priority: 1)
    private let holiday = ConnectionConfiguration(url: "https://192.168.3.10:8443", username: "", password: "", priority: 0)

    @Test("Items of a home are only asked for on that home's connections")
    func homeItemsOnHomeConnections() async {
        let stream = ItemEventStream()
        await stream.setItems(["AussenShellyHT_temperature"], for: "widget", servers: [local.identity, cloud.identity])

        #expect(await stream.trackedItems(on: local) == ["AussenShellyHT_temperature"])
        #expect(await stream.trackedItems(on: cloud) == ["AussenShellyHT_temperature"])
        #expect(await stream.trackedItems(on: holiday).isEmpty)
        #expect(await stream.trackedItems(on: nil).isEmpty)
    }

    @Test("Items of a home aren't asked for on the same URL with another account, e.g. a shared cloud")
    func homeItemsNotOnOtherAccount() async {
        let stream = ItemEventStream()
        await stream.setItems(["AussenShellyHT_temperature"], for: "widget", servers: [local.identity, cloud.identity])
        var otherAccount = cloud
        otherAccount.username = "holiday@example.com"

        #expect(await stream.trackedItems(on: otherAccount).isEmpty)
    }

    @Test("Items without connections are asked for on any server, alongside a home's own")
    func itemsWithoutConnections() async {
        let stream = ItemEventStream()
        await stream.setItems(["NotificationItem"], for: "default")
        await stream.setItems(["AussenShellyHT_temperature"], for: "widget", servers: [local.identity])

        #expect(await stream.trackedItems(on: holiday) == ["NotificationItem"])
        #expect(await stream.trackedItems(on: local) == ["NotificationItem", "AussenShellyHT_temperature"])
    }

    @Test("A connection change drops the previous connection's session at once")
    func connectionChangeDropsSession() async {
        let stream = ItemEventStream()
        await stream.startSession(id: "previous", on: local)

        await stream.updateConnection(ConnectionInfo(configuration: holiday, version: 3))

        #expect(await !stream.hasSession)
        await stream.updateConnection(nil) // stops the listener the change started
    }
}
