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

import CarPlay
@testable import openHAB
import OpenHABCore
import Testing

// MARK: - Choosing a layout

extension CarPlaySitemapStructureTests {
    func switches(_ count: Int) -> [OpenHABWidget] {
        (0 ..< count).map { switchWidget(id: "s\($0)", label: "Switch \($0)") }
    }

    /// Draws the page and returns the layout it got.
    func layout(_ widgets: [OpenHABWidget], title: String = "P") throws -> CarPlayLayout? {
        let page = OpenHABPage(pageId: "p", title: title, link: "", leaf: false, widgets: widgets, icon: "")
        delegate.currentPage = page
        try delegate.updateTemplate(page: page, service: service())
        delegate.refreshTask?.cancel()
        return delegate.currentLayout
    }

    @Test
    func simpleSwitchesUseTheGrid() throws {
        #expect(try layout(switches(8), title: "Car") == .grid)

        let template = try #require(delegate.renderedGrid?.template)
        #expect(template.title == "Car")
        #expect(template.gridButtons.map(\.titleVariants.first) == switches(8).map(\.displayState.labelText))

        _ = try layout(switches(8), title: "")
        #expect(template.title.isEmpty)
        #expect(delegate.currentListTemplate == nil)
    }

    @Test
    func framesDoNotStopTheGrid() throws {
        #expect(try layout([frame(id: "f", label: "Lights", children: switches(2))]) == .grid)
        #expect(delegate.renderedGrid?.ids == ["s0", "s1"])
    }

    @Test
    func anythingElseUsesTheList() throws {
        #expect(try layout(switches(9)) == .list)
        #expect(try layout(switches(2) + [numberWidget(id: "n", state: "1")]) == .list)
        #expect(delegate.renderedGrid == nil)
    }

    @Test
    func switchesThatNeedAChoiceDoNotFitTheGrid() {
        let choices = switchWidget(id: "w", label: "Alarm")
        choices.mappings = [
            OpenHABWidgetMapping(command: "A", label: "A"),
            OpenHABWidgetMapping(command: "B", label: "B")
        ]
        let shutterItem = OpenHABItem(
            name: "R", type: "Rollershutter", state: "0", link: "", label: "R",
            groupType: nil, stateDescription: nil, commandDescription: nil,
            members: [], category: nil, options: nil
        )

        #expect(!CarPlaySceneDelegate.fitsGrid([choices]))
        #expect(!CarPlaySceneDelegate.fitsGrid([
            widget(id: "r", label: "Blinds", type: .switchWidget, item: shutterItem)
        ]))
    }

    @Test
    func aLoneGroupIsAPlainListThatStaysLive() throws {
        #expect(try layout([groupWidget(id: "g1", icon: "light")]) == .list)
        #expect(delegate.subscribedPageId == "g1")
        #expect(delegate.renderedItemKeys.contains { $0.hasPrefix("g1_0|") })
        #expect(delegate.headerButtonIds.isEmpty)
        #expect(delegate.currentTabBarTemplate == nil)
    }

    @Test
    func aGroupWithLooseItemsKeepsItsTabs() throws {
        let mixed = switches(1) + [groupWidget(id: "g1", icon: "none")]
        #expect(try layout(mixed) == .tabBar)
        #expect(delegate.currentGroupIds == [CarPlaySceneDelegate.defaultGroupId, "g1"])
    }

    @Test
    func theLayoutFollowsSitemapChanges() throws {
        #expect(try layout(switches(2)) == .grid)
        #expect(try layout([groupWidget(id: "g1", icon: "none"), groupWidget(id: "g2", icon: "none")]) == .tabBar)
        #expect(delegate.renderedGrid == nil)

        #expect(try layout([groupWidget(id: "g2", icon: "none")]) == .list)
        #expect(delegate.subscribedPageId == "g2")

        #expect(try layout(switches(2)) == .grid)
        #expect(delegate.subscribedPageId == nil)
        #expect(delegate.currentListTemplate == nil)
    }

    // MARK: - Grid buttons

    @Test
    func aTapSendsTheOppositeState() {
        let light = switchWidget(id: "w", label: "Porch")
        #expect(CarPlaySceneDelegate.tapMapping(for: light)?.command == "OFF")
        light.item?.state = "OFF"
        #expect(CarPlaySceneDelegate.tapMapping(for: light)?.command == "ON")
    }

    @Test
    func aTapSendsPressAndRelease() {
        let gate = switchWidget(id: "w", label: "Gate")
        gate.mappings = [OpenHABWidgetMapping(command: "ON", label: "Gate", releaseCommand: "OFF")]
        #expect(CarPlaySceneDelegate.fitsGrid([gate]))
        #expect(CarPlaySceneDelegate.tapMapping(for: gate)?.releaseCommand == "OFF")

        let button = switchWidget(id: "w", label: "Gate")
        button.command = "OPEN"
        #expect(CarPlaySceneDelegate.tapMapping(for: button)?.command == "OPEN")
    }

    @Test
    func buttonsAreReplacedOnlyWhenTheyChange() throws {
        _ = try layout([switchWidget(id: "w", label: "Porch")])
        let template = try #require(delegate.renderedGrid?.template)
        let button = try #require(template.gridButtons.first)

        _ = try layout([switchWidget(id: "w", label: "Porch")])
        #expect(template.gridButtons.first === button)

        // CarPlay redraws the grid only for new buttons.
        _ = try layout([switchWidget(id: "w", label: "Porch Light")])
        #expect(delegate.renderedGrid?.template === template)
        #expect(template.gridButtons.first !== button)
        #expect(template.gridButtons.first?.titleVariants == ["Porch Light"])
    }

    @Test
    func quickRepeatTapsAreIgnored() {
        let now = Date.now
        #expect(delegate.acceptsTap(on: "gate", now: now))
        #expect(!delegate.acceptsTap(on: "gate", now: now + 0.5))
        #expect(delegate.acceptsTap(on: "light", now: now + 0.5))
        #expect(delegate.acceptsTap(on: "gate", now: now + CarPlaySceneDelegate.gridTapInterval))
    }

    func garage(state: String) -> OpenHABWidget {
        let door = switchWidget(id: "w", label: "Garage")
        door.icon = "iconify:mdi:garage"
        door.item?.state = state
        return door
    }

    /// Marks the garage icon as loading, so nothing is fetched. Returns its key.
    func startLoadingGarageIcon() throws -> String {
        delegate.currentConnection = connection("https://example.invalid", home: UUID())
        let door = garage(state: "ON")
        let key = try #require(delegate.iconURL(name: door.icon, widget: door)?.absoluteString)
        delegate.pendingIconURLs.insert(key)
        return key
    }

    @Test
    func aButtonFollowsTheStateWhileItsIconLoads() throws {
        _ = try startLoadingGarageIcon()

        _ = try layout([garage(state: "ON")])
        let open = try #require(delegate.renderedGrid?.template.gridButtons.first?.image.pngData())
        _ = try layout([garage(state: "OFF")])
        let closed = try #require(delegate.renderedGrid?.template.gridButtons.first?.image.pngData())

        #expect(open != closed)
    }

    @Test
    func aLoadedIconIsDrawnAfterAPageRefresh() throws {
        let key = try startLoadingGarageIcon()
        _ = try layout([garage(state: "ON")])
        _ = try layout([garage(state: "ON")])
        delegate.currentService = try service()
        #expect(delegate.renderedGrid?.keys["w"]?.contains(key) == false)

        let icon = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { _ in }
        delegate.showLoadedIcon(icon, for: key)

        #expect(delegate.renderedGrid?.keys["w"]?.contains(key) == true)
    }
}
