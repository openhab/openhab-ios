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

import CarPlay
@testable import openHAB
import OpenHABCore
import Testing

@MainActor
struct CarPlaySitemapStructureTests {
    // MARK: - Fixtures

    let delegate = CarPlaySceneDelegate()

    func page(widgets: [OpenHABWidget]) -> OpenHABPage {
        OpenHABPage(pageId: "p", title: "P", link: "", leaf: false, widgets: widgets, icon: "")
    }

    func item() -> OpenHABItem {
        OpenHABItem(
            name: "I", type: "Switch", state: "ON", link: "", label: "I",
            groupType: nil, stateDescription: nil, commandDescription: nil,
            members: [], category: nil, options: nil
        )
    }

    func frame(id: String, label: String, children: [OpenHABWidget]) -> OpenHABWidget {
        widget(id: id, label: label, type: .frame, item: nil, children: children)
    }

    func switchWidget(id: String, label: String) -> OpenHABWidget {
        widget(id: id, label: label, type: .switchWidget, item: item())
    }

    func numberItem(state: String) -> OpenHABItem {
        OpenHABItem(
            name: "N", type: "Number", state: state, link: "", label: "N",
            groupType: nil, stateDescription: nil, commandDescription: nil,
            members: [], category: nil, options: nil
        )
    }

    func numberWidget(id: String, state: String) -> OpenHABWidget {
        widget(id: id, label: "Dimmer", type: .slider, item: numberItem(state: state))
    }

    /// A String item, so `iconState()` returns the raw state unparsed.
    func rawStateWidget(id: String, state: String) -> OpenHABWidget {
        let item = OpenHABItem(
            name: "S", type: "String", state: state, link: "", label: "S",
            groupType: nil, stateDescription: nil, commandDescription: nil,
            members: [], category: nil, options: nil
        )
        return widget(id: id, label: "Group", type: .text, item: item)
    }

    func widget(id: String,
                label: String,
                type: OpenHABWidget.WidgetType,
                item: OpenHABItem?,
                icon: String = "text",
                linkedPage: OpenHABPage? = nil,
                children: [OpenHABWidget] = []) -> OpenHABWidget {
        OpenHABWidget(
            widgetId: id, label: label, icon: icon, type: type,
            url: nil, period: nil, minValue: nil, maxValue: nil, step: nil,
            refresh: nil, height: nil, isLeaf: nil, iconColor: nil,
            labelColor: nil, valueColor: nil, service: nil, state: nil,
            text: nil, legend: nil, inputHint: nil, encoding: nil,
            item: item, linkedPage: linkedPage, mappings: [], widgets: children,
            visibility: true, switchSupport: nil, forceAsItem: nil,
            labelSource: .sitemapDefinition, releaseOnly: nil
        )
    }

    /// A `Text` widget linking to a page with one switch.
    func groupWidget(id: String, icon: String) -> OpenHABWidget {
        let linked = OpenHABPage(
            pageId: id, title: id, link: "", leaf: true,
            widgets: [switchWidget(id: "\(id)_0", label: "Switch")], icon: ""
        )
        return widget(id: id, label: id, type: .text, item: nil, icon: icon, linkedPage: linked)
    }

    func service() throws -> OpenAPIService {
        try OpenAPIService(connectionConfiguration: ConnectionConfiguration(
            url: "https://example.invalid", username: "", password: "",
            supportsNotifications: false, priority: 0
        ))
    }

    // MARK: - Frames

    @Test
    func framesBecomeSectionsWithoutDuplicatingChildren() {
        let page = page(widgets: [
            frame(id: "1_0", label: "All Lights", children: [
                switchWidget(id: "1_00", label: "All Lights ON/OFF")
            ]),
            frame(id: "1_1", label: "Floors", children: [
                switchWidget(id: "1_10", label: "First Floor"),
                switchWidget(id: "1_11", label: "Second Floor")
            ])
        ])

        let sections = delegate.widgetSections(of: page.widgets)

        #expect(sections.count == 2)
        #expect(sections.map(\.header) == ["All Lights", "Floors"])
        #expect(sections.map(\.widgets.count) == [1, 2])
        #expect(sections.flatMap { $0.widgets.map(\.widgetId) } == ["1_00", "1_10", "1_11"])
    }

    @Test
    func widgetsOutsideAnyFrameFormAnUnheadedSection() {
        let page = page(widgets: [
            switchWidget(id: "1_0", label: "Porch"),
            frame(id: "1_1", label: "Kitchen", children: [switchWidget(id: "1_10", label: "Island")])
        ])

        let sections = delegate.widgetSections(of: page.widgets)

        #expect(sections.count == 2)
        #expect(sections[0].header == nil)
        #expect(sections[0].widgets.map(\.widgetId) == ["1_0"])
        #expect(sections[1].header == "Kitchen")
    }

    @Test
    func frameWithNoRenderableChildrenIsOmitted() {
        let page = page(widgets: [
            frame(id: "1_0", label: "Cameras", children: [
                widget(id: "1_00", label: "Front Door", type: .image, item: nil)
            ])
        ])

        #expect(delegate.widgetSections(of: page.widgets).isEmpty)
    }

    @Test
    func emptyFrameLabelYieldsNoHeader() {
        let page = page(widgets: [
            frame(id: "1_0", label: "", children: [switchWidget(id: "1_00", label: "Lamp")])
        ])

        #expect(delegate.widgetSections(of: page.widgets).first?.header == nil)
    }

    // MARK: - Compatibility

    @Test
    func rendersSwitchesSetpointsSlidersSelectionsAndValues() {
        for type in [OpenHABWidget.WidgetType.switchWidget, .setpoint, .slider, .selection, .text] {
            #expect(
                delegate.isCompatible(widget(id: "w", label: "W", type: type, item: item())),
                "expected \(type) to be renderable"
            )
        }
    }

    @Test
    func tappingAValueRowCompletes() {
        let row = delegate.makeTextItem(for: widget(id: "w", label: "Temperature", type: .text, item: item()))
        var completed = false
        row.handler?(row) {
            completed = true
        }
        #expect(completed)
    }

    @Test
    func skipsWidgetsWithNoItemAndUnsupportedTypes() {
        #expect(!delegate.isCompatible(widget(id: "w", label: "W", type: .switchWidget, item: nil)))
        for type in [OpenHABWidget.WidgetType.image, .chart, .webview, .frame] {
            #expect(
                !delegate.isCompatible(widget(id: "w", label: "W", type: type, item: item())),
                "expected \(type) to be skipped"
            )
        }
    }

    // MARK: - Retry pacing

    @Test
    func retryBacksOffAndCaps() {
        #expect(CarPlaySceneDelegate.retryDelay(failures: 0) == 2)
        #expect(CarPlaySceneDelegate.retryDelay(failures: 1) == 2)
        #expect(CarPlaySceneDelegate.retryDelay(failures: 2) == 4)
        #expect(CarPlaySceneDelegate.retryDelay(failures: 3) == 8)
        #expect(CarPlaySceneDelegate.retryDelay(failures: 20) == 30)
    }

    @Test
    func rollershutterFallbackCarriesTheThreeStandardCommands() {
        #expect(CarPlaySceneDelegate.rollershutterMappings.map(\.command) == ["UP", "STOP", "DOWN"])
    }

    // MARK: - Widget-level press/release

    @Test
    func widgetLevelMappingCarriesPressAndRelease() {
        let w = switchWidget(id: "1_0", label: "Gate")
        w.command = "ON"
        w.releaseCommand = "OFF"

        let mapping = CarPlaySceneDelegate.widgetLevelMapping(for: w)

        #expect(mapping?.command == "ON")
        #expect(mapping?.releaseCommand == "OFF")
    }

    @Test
    func releaseOnlyWidgetSuppressesThePressCommand() {
        let w = switchWidget(id: "1_0", label: "Gate")
        w.command = "ON"
        w.releaseCommand = "OFF"
        w.releaseOnly = true

        let mapping = CarPlaySceneDelegate.widgetLevelMapping(for: w)

        #expect(mapping?.command.isEmpty == true)
        #expect(mapping?.releaseCommand == "OFF")
    }

    @Test
    func widgetWithNeitherCommandYieldsNoMapping() {
        #expect(CarPlaySceneDelegate.widgetLevelMapping(for: switchWidget(id: "1_0", label: "Lamp")) == nil)
    }

    // MARK: - Icon state quantisation

    @Test
    func degenerateIconStateFallsBackToTheRawStringInsteadOfTrapping() {
        for raw in ["NaN", "inf", "-inf", "1e300", "-1e300"] {
            let quantised = CarPlaySceneDelegate.quantisedIconState(rawStateWidget(id: "1_0", state: raw))
            #expect(quantised == raw, "\(raw) should pass through, got \(quantised ?? "nil")")
        }
    }

    @Test
    func iconStateRoundsToNearestTen() {
        let cases: [(String, String)] = [("0", "0"), ("4", "0"), ("5", "10"), ("6", "10"), ("54", "50"), ("100", "100")]
        for (state, expected) in cases {
            let quantised = CarPlaySceneDelegate.quantisedIconState(numberWidget(id: "1_0", state: state))
            #expect(quantised == expected, "\(state) should quantise to \(expected), got \(quantised ?? "nil")")
        }
    }

    // MARK: - Layout switching

    @Test
    func droppingAllGroupsClearsHeaderButtonsAndSubscription() throws {
        let service = try service()
        defer { delegate.streamTask?.cancel() }
        let grouped = page(widgets: [groupWidget(id: "g1", icon: "light"), groupWidget(id: "g2", icon: "light")])
        delegate.updateTemplate(page: grouped, service: service)
        delegate.updateTemplate(page: page(widgets: [numberWidget(id: "n", state: "1")]), service: service)

        #expect(delegate.currentLayout == .list)
        #expect(delegate.headerButtonIds.isEmpty)
        if #available(iOS 26.0, *) {
            #expect(delegate.currentListTemplate?.headerGridButtons?.isEmpty ?? true)
        }
        #expect(delegate.subscribedPageId == nil)
    }

    @Test
    func returningFromTabBarRestoresHeaderButtons() throws {
        guard #available(iOS 26.0, *) else { return }
        let service = try service()
        defer { delegate.streamTask?.cancel() }
        let withIcons = page(widgets: [groupWidget(id: "g1", icon: "light"), groupWidget(id: "g2", icon: "light")])
        let withoutIcons = page(widgets: [groupWidget(id: "g1", icon: "none"), groupWidget(id: "g2", icon: "none")])

        delegate.updateTemplate(page: withIcons, service: service)
        delegate.updateTemplate(page: withoutIcons, service: service)
        #expect(delegate.currentLayout == .tabBar)

        delegate.updateTemplate(page: withIcons, service: service)
        #expect(delegate.currentLayout == .groupedList)
        #expect(delegate.currentTabBarTemplate == nil)
        #expect(delegate.currentListTemplate?.headerGridButtons?.count == 2)
    }

    // MARK: - Pending step

    @Test
    func repeatedStepsBuildOnTheLastSentValue() throws {
        let service = try service()
        let light = numberWidget(id: "1_11", state: "32")
        delegate.sendStep(for: light, decreasing: false, service: service)
        delegate.sendStep(for: light, decreasing: false, service: service)

        #expect(delegate.pendingStep?.value == 34)
        #expect(delegate.stepperValue(for: light) == 34)
    }

    @Test
    func pendingValueKeepsTheServerFormat() throws {
        let service = try service()
        let light = widget(id: "1_11", label: "Office [32 %]", type: .slider, item: numberItem(state: "32"))
        delegate.sendStep(for: light, decreasing: false, service: service)

        #expect(delegate.stepperTitle(for: light) == "Office 33 %")
    }

    @Test(arguments: [
        ("21,5 °C", 22.0, "22 °C"),
        ("-3 °C", -2.0, "-2 °C"),
        ("no number", 1.0, nil)
    ] as [(String, Double, String?)])
    func labelValueSwapsInTheNumber(label: String, value: Double, expected: String?) {
        let ds = widget(id: "w", label: "Temp [\(label)]", type: .setpoint, item: numberItem(state: "0")).displayState
        #expect(ds.labelValue(showing: value) == expected)
    }

    @Test
    func pendingStepEndsOnConfirmationOrExpiry() {
        let sentAt = Date.now
        let pending = PendingStep(widgetId: "w", value: 34, sentAt: sentAt)

        #expect(pending.isActive(for: "w", confirmed: 32, now: sentAt))
        #expect(!pending.isActive(for: "w", confirmed: 34, now: sentAt))
        #expect(!pending.isActive(for: "other", confirmed: 32, now: sentAt))
        #expect(!pending.isActive(for: "w", confirmed: 32, now: sentAt + PendingStep.lifetime))
    }

    @Test
    func leavingTheStepperDropsThePendingValue() {
        delegate.pendingStep = PendingStep(widgetId: "1_11", value: 34, sentAt: .now)
        delegate.resetRenderState()
        #expect(delegate.pendingStep == nil)
    }

    @Test(arguments: [
        ("https://api.iconify.design/mdi/lock.svg?height=64", true),
        ("https://api.iconify.design/mdi/lock.svg?height=64&color=%23FF0000", false),
        ("https://example.invalid/icon/lock?format=SVG", false)
    ])
    func onlyUncolouredIconifyIconsAreTinted(url: String, tinted: Bool) throws {
        #expect(try CarPlaySceneDelegate.isTintable(#require(URL(string: url))) == tinted)
    }

    @Test(arguments: [
        ("OFF", ["ON", "OFF"], 1),
        ("on", ["ON", "OFF"], 0),
        ("40", ["ON", "OFF"], 0),
        ("0", ["ON", "OFF"], 1),
        ("NULL", ["ON", "OFF"], nil),
        ("heat", ["off", "heat", "cool"], 1),
        ("DISARM", ["DISARM", "ARM_STAY"], 0),
        ("0", ["UP", "STOP", "DOWN"], nil)
    ] as [(String, [String], Int?)])
    func selectedOptionFollowsTheState(state: String, commands: [String], expected: Int?) {
        let mappings = commands.map { OpenHABWidgetMapping(command: $0, label: $0) }
        let widget = widget(id: "w", label: "W", type: .switchWidget, item: numberItem(state: state))
        #expect(CarPlaySceneDelegate.selectedIndex(of: mappings, for: widget) == expected)
    }

    @Test
    func choiceScreenChecksTheCurrentOption() throws {
        let light = widget(id: "w", label: "Front Yard", type: .switchWidget, item: numberItem(state: "OFF"))
        let section = try delegate.choiceSection(for: light, mappings: CarPlaySceneDelegate.onOffMappings, service: service())
        let rows = section.items.compactMap { $0 as? CPListItem }

        #expect(section.header == String(localized: "carplay_off"))
        #expect(section.headerImage != nil)
        #expect(rows.map { $0.accessoryImage != nil } == [false, true])
        #expect(try delegate.makeListItem(for: light, service: service()).detailText == String(localized: "carplay_off"))
    }

    @Test
    func choiceHeaderShowsTheValueWhenNoOptionMatches() throws {
        let door = widget(id: "w", label: "Garage [0 %]", type: .switchWidget, item: numberItem(state: "0"))
        let section = try delegate.choiceSection(
            for: door, mappings: CarPlaySceneDelegate.rollershutterMappings, service: service()
        )

        #expect(section.header == "0 %")
        let rows = section.items.compactMap { $0 as? CPListItem }
        #expect(rows.allSatisfy { $0.accessoryImage == nil })
    }

    @Test
    func rowAndChoiceScreenShowTheSameState() throws {
        let alarm = widget(id: "w", label: "Alarm [Disarmed]", type: .switchWidget, item: numberItem(state: "DISARM"))
        let mappings = [OpenHABWidgetMapping(command: "DISARM", label: "Disarm")]
        let service = try service()

        let row = delegate.makeChoiceRow(for: alarm, mappings: mappings, service: service)
        let section = delegate.choiceSection(for: alarm, mappings: mappings, service: service)
        #expect(row.detailText == "Disarmed")
        #expect(section.header == "Disarmed")
    }

    @Test
    func drawnIconsAreReused() {
        var draws = 0
        let draw = { () -> UIImage in
            draws += 1
            return UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { _ in }
        }
        let first = delegate.drawn("icon", size: 8, image: draw)
        let second = delegate.drawn("icon", size: 8, image: draw)
        _ = delegate.drawn("icon", size: 16, image: draw)

        #expect(first === second)
        #expect(draws == 2)
    }

    @Test
    func switchingGroupsBeforeListeningDoesNotRestartTheStream() {
        delegate.repointSubscription(to: "1_0")

        #expect(delegate.subscribedPageId == "1_0")
        #expect(delegate.streamTask == nil)
        #expect(delegate.refreshTask == nil)
    }

    @Test
    func switchingGroupsWhileListeningRepointsInPlace() {
        let reader = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        delegate.sseReader = reader
        delegate.repointSubscription(to: "1_0")

        #expect(reader.isCancelled)
        #expect(delegate.streamTask == nil)
        #expect(delegate.refreshTask != nil)
        delegate.refreshTask?.cancel()
    }

    @Test
    func switchingGroupsWhileSubscribingIsNotMissed() async {
        let connection = ConnectionInfo(
            configuration: ConnectionConfiguration(url: "https://example.invalid", username: "", password: ""),
            version: 1
        )
        var opened: [String] = []

        await delegate.runSSE(sitemapName: "car", connection: connection) { pageId in
            opened.append(pageId)
            if opened.count == 1 {
                delegate.repointSubscription(to: "1_0")
            }
            return AsyncStream { $0.finish() }
        }

        #expect(opened == ["car", "1_0"])
    }
}

// MARK: - Connection changes

extension CarPlaySitemapStructureTests {
    func connection(_ url: String, home: UUID) -> ConnectionInfo {
        ConnectionInfo(
            configuration: ConnectionConfiguration(url: url, username: "", password: ""),
            version: 1,
            homeId: home
        )
    }

    @Test
    func aNewConnectionTakesOverCommandsAndRestartsTheStream() throws {
        let home = UUID()
        let local = try service()
        let oldStream = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        delegate.currentHomeId = home
        delegate.currentConnection = connection("https://local.invalid", home: home)
        delegate.currentService = local
        delegate.streamTask = oldStream

        let remote = connection("https://remote.invalid", home: home)
        delegate.followConnection(remote)
        delegate.streamTask?.cancel()

        #expect(oldStream.isCancelled)
        #expect(delegate.currentConnection == remote)
        #expect(delegate.currentService !== local)
        // A row drawn before the change sends over the new connection.
        #expect(delegate.commandService(drawnWith: local) === delegate.currentService)
    }

    @Test
    func otherConnectionStatesLeaveTheStreamAlone() {
        let home = UUID()
        let local = connection("https://local.invalid", home: home)
        let remote = connection("https://remote.invalid", home: home)
        delegate.currentHomeId = home

        // Still starting.
        delegate.followConnection(remote)
        #expect(delegate.streamTask == nil)

        delegate.currentConnection = local
        delegate.followConnection(nil)
        delegate.followConnection(local)
        delegate.followConnection(connection("https://remote.invalid", home: UUID()))
        #expect(delegate.streamTask == nil)
        #expect(delegate.currentConnection == local)
    }

    // MARK: - Double taps

    @Test
    func doubleTappingARowOpensOneScreen() throws {
        let service = try service()
        let light = switchWidget(id: "w", label: "Porch")
        delegate.pushChoiceDetail(for: light, mappings: CarPlaySceneDelegate.onOffMappings, service: service)
        let first = try #require(delegate.detailTemplate?.template)
        delegate.pushChoiceDetail(for: light, mappings: CarPlaySceneDelegate.onOffMappings, service: service)
        delegate.pushStepperDetail(for: numberWidget(id: "n", state: "1"), service: service)

        #expect(delegate.detailTemplate?.template === first)
    }

    @Test
    func anOptionIsUsedOncePerScreen() throws {
        let service = try service()
        let light = switchWidget(id: "w", label: "Porch")
        delegate.pushChoiceDetail(for: light, mappings: CarPlaySceneDelegate.onOffMappings, service: service)
        let template = try #require(delegate.detailTemplate?.template as? CPListTemplate)
        let row = try #require(template.sections.first?.items.first as? CPListItem)

        var completions = 0
        row.handler?(row) { completions += 1 }
        #expect(delegate.choiceSent)
        #expect(delegate.detailTemplate == nil)

        // Ignored, so it leaves a newer screen alone.
        delegate.detailTemplate = .choice(template, "w", CarPlaySceneDelegate.onOffMappings)
        row.handler?(row) { completions += 1 }
        #expect(delegate.detailTemplate != nil)
        #expect(completions == 2)

        delegate.detailTemplate = nil
        delegate.pushChoiceDetail(for: light, mappings: CarPlaySceneDelegate.onOffMappings, service: service)
        #expect(!delegate.choiceSent)
    }

    // MARK: - Step commands

    @Test
    func steppingLeavesNoFloatNoise() {
        #expect((0.1 + 0.2).droppingFloatNoise == 0.3)
        #expect(NumberState(value: (0.1 + 0.2).droppingFloatNoise, unit: nil).commandString == "0.3")
        #expect(21.55.droppingFloatNoise == 21.55)
    }

    @Test(arguments: [("21.5 °C", "°C"), ("21.5", nil)] as [(String, String?)])
    func unitFallsBackToTheItemState(state: String, expected: String?) {
        #expect(CarPlaySceneDelegate.unit(for: numberWidget(id: "w", state: state)) == expected)
    }

    // MARK: - Failed icons

    @Test
    func failedIconsWaitBeforeRetrying() {
        let failedAt = Date.now
        #expect(delegate.shouldFetchIcon("icon", now: failedAt))
        delegate.failedIcons["icon"] = failedAt

        #expect(!delegate.shouldFetchIcon("icon", now: failedAt + 1))
        #expect(delegate.shouldFetchIcon("icon", now: failedAt + CarPlaySceneDelegate.iconRetryInterval))
    }

    @Test
    func templateIconsGetLightAndDarkVersions() throws {
        let dot = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
            .image { _ in
                UIRectFill(CGRect(x: 0, y: 0, width: 8, height: 8))
            }
            .withRenderingMode(.alwaysTemplate)
        let asset = try #require(delegate.squared(dot, to: 8).imageAsset)

        let dark = try #require(asset.image(with: UITraitCollection(userInterfaceStyle: .dark)).centreBrightness)
        let light = try #require(asset.image(with: UITraitCollection(userInterfaceStyle: .light)).centreBrightness)
        #expect(dark > 0.9)
        #expect(light < 0.1)
    }
}

private extension UIImage {
    var centreBrightness: CGFloat? {
        guard let cgImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let drawn = pixel.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cgImage, in: CGRect(
                x: -CGFloat(cgImage.width) / 2,
                y: -CGFloat(cgImage.height) / 2,
                width: CGFloat(cgImage.width),
                height: CGFloat(cgImage.height)
            ))
            return true
        }
        return drawn ? CGFloat(pixel[0]) / 255 : nil
    }
}
