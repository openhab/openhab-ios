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

@testable import OpenHABCore
import Testing

@MainActor
struct CommandConfirmerTests {
    @Test(arguments: [nil, ""])
    func runsRightAwayWithoutMessage(message: String?) {
        let confirmer = CommandConfirmer()
        var runs = 0
        confirmer.run(confirming: message) { runs += 1 }
        #expect(runs == 1)
        #expect(!confirmer.isPresented)
    }

    @Test
    func holdsTheActionUntilConfirmed() throws {
        let confirmer = CommandConfirmer()
        var events: [String] = []
        confirmer.run(confirming: "Sure?", onCancel: { events.append("cancel") }, action: { events.append("action") })
        #expect(events.isEmpty)

        let request = try #require(confirmer.request)
        #expect(request.message == "Sure?")
        confirmer.confirm(request)
        #expect(events == ["action"])
        #expect(!confirmer.isPresented)
    }

    @Test
    func showsTheDetailBelowTheMessage() {
        let confirmer = CommandConfirmer()
        confirmer.run(confirming: "Sure?", detail: "20 → 21") {}
        #expect(confirmer.request?.message == "Sure?\n20 → 21")
    }

    @Test
    func detailAloneDoesNotAsk() {
        let confirmer = CommandConfirmer()
        var runs = 0
        confirmer.run(confirming: nil, detail: "20 → 21") { runs += 1 }
        #expect(runs == 1)
        #expect(!confirmer.isPresented)
    }

    /// The alert may close its binding before the button's action runs.
    @Test
    func confirmsAfterTheAlertClosed() throws {
        let confirmer = CommandConfirmer()
        var runs = 0
        confirmer.run(confirming: "Sure?") { runs += 1 }
        let request = try #require(confirmer.request)
        confirmer.isPresented = false
        confirmer.confirm(request)
        #expect(runs == 1)
    }

    @Test
    func cancelRunsOnlyTheCancelAction() throws {
        let confirmer = CommandConfirmer()
        var events: [String] = []
        confirmer.run(confirming: "Sure?", onCancel: { events.append("cancel") }, action: { events.append("action") })
        try confirmer.cancel(#require(confirmer.request))
        #expect(events == ["cancel"])
        #expect(!confirmer.isPresented)
    }

    @Test
    func openQuestionStaysWhenAnotherArrives() throws {
        let confirmer = CommandConfirmer()
        var events: [String] = []
        confirmer.run(confirming: "First?", onCancel: { events.append("cancel first") }, action: { events.append("first") })
        confirmer.run(confirming: "Second?", onCancel: { events.append("cancel second") }, action: { events.append("second") })
        #expect(events == ["cancel second"])

        let request = try #require(confirmer.request)
        #expect(request.message == "First?")
        confirmer.confirm(request)
        #expect(events == ["cancel second", "first"])
    }

    @Test
    func eventWithoutMessageClearsIt() {
        let widget = OpenHABWidget()
        widget.widgetId = "0600"
        #expect(widget.apply(event: OpenHABSitemapWidgetEvent(widgetId: "0600", commandConfirmMessage: "Sure?")) == .applied)
        #expect(widget.displayState.needsConfirmation)
        #expect(widget.apply(event: OpenHABSitemapWidgetEvent(widgetId: "0600", state: "ON")) == .applied)
        #expect(!widget.displayState.needsConfirmation)
        #expect(widget.apply(event: OpenHABSitemapWidgetEvent(widgetId: "0600")) == .unchanged)
    }

    /// `confirmCmd=[== ON="Really switch off?"]`: the server sends the message only while the item is ON.
    @Test
    func reloadedPageSetsAndClearsMessage() {
        let onScreen = OpenHABWidget()
        let whileOn = OpenHABWidget()
        whileOn.state = "ON"
        whileOn.commandConfirmMessage = "Really switch off?"
        onScreen.update(from: whileOn)
        #expect(onScreen.state == "ON")
        #expect(onScreen.commandConfirmMessage == "Really switch off?")

        let whileOff = OpenHABWidget()
        whileOff.state = "OFF"
        onScreen.update(from: whileOff)
        #expect(onScreen.state == "OFF")
        #expect(!onScreen.displayState.needsConfirmation)
    }

    @Test
    func reloadedPageKeepsChildrenOnScreen() {
        let child = OpenHABWidget()
        child.widgetId = "0001"
        let newChild = OpenHABWidget()
        newChild.widgetId = "0001"
        let added = OpenHABWidget()
        added.widgetId = "0002"
        let fetched = OpenHABWidget()
        fetched.widgets = [newChild, added]

        let parent = OpenHABWidget()
        parent.update(from: fetched, keeping: ["0001": child])
        #expect(parent.widgets.elementsEqual([child, added], by: ===))
    }

    @Test
    func onlyMappingsWithReleaseAreBlocked() {
        let widget = OpenHABWidget()
        let hold = OpenHABWidgetMapping(command: "ON", label: "Hold", releaseCommand: "OFF")
        let tap = OpenHABWidgetMapping(command: "ON", label: "Tap")
        widget.mappings = [hold, tap]
        #expect(!widget.displayState.isPressReleaseBlocked(for: hold))
        widget.commandConfirmMessage = "Sure?"
        #expect(widget.displayState.isPressReleaseBlocked(for: hold))
        #expect(!widget.displayState.isPressReleaseBlocked(for: tap))
    }
}
