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

struct WidgetItemRegistryTests {
    private let home = UUID()
    private let otherHome = UUID()

    @Test("A home's widget items don't include another home's")
    func itemNamesOfOneHome() async throws {
        let registry = try makeRegistry()
        await registry.registerItem(name: "Kitchen_Light", homeId: home)
        await registry.registerItem(name: "Garden_Temperature", homeId: home)
        await registry.registerItem(name: "Holiday_Plug", homeId: otherHome)

        #expect(await Set(registry.itemNames(ofHome: home)) == ["Kitchen_Light", "Garden_Temperature"])
        #expect(await registry.itemNames(ofHome: otherHome) == ["Holiday_Plug"])
    }

    @Test("A home without widgets has no widget items")
    func itemNamesOfHomeWithoutWidgets() async throws {
        let registry = try makeRegistry()
        await registry.registerItem(name: "Holiday_Plug", homeId: otherHome)

        #expect(await registry.itemNames(ofHome: home).isEmpty)
    }

    @Test("An item shown for two homes is each home's")
    func sameItemNameInTwoHomes() async throws {
        let registry = try makeRegistry()
        await registry.registerItem(name: "Light", homeId: home)
        await registry.registerItem(name: "Light", homeId: otherHome)
        await registry.unregisterItem(name: "Light", homeId: otherHome)

        #expect(await registry.itemNames(ofHome: home) == ["Light"])
        #expect(await registry.itemNames(ofHome: otherHome).isEmpty)
    }

    private func makeRegistry() throws -> WidgetItemRegistry {
        let suiteName = "WidgetItemRegistryTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return WidgetItemRegistry(defaults: defaults)
    }
}
