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

#if DEBUG
import OpenHABCore
import SwiftUI

/// One row of each kind that sends commands, all with a confirmation message, for
/// `CommandConfirmationUITests`. Nothing reaches a server: without one the page queues its
/// commands, and the first line lists them.
struct UITestCommandConfirmationView: View {
    @StateObject private var viewModel = SitemapPageViewModel(widgets: Self.makeWidgets())
    @State private var questionCount = 0

    private var sentCommands: String {
        viewModel.queuedCommands
            .map { "\($0.key)=\($0.value.command)" }
            .sorted()
            .joined(separator: " ")
    }

    var body: some View {
        List {
            Text(sentCommands.isEmpty ? "none" : sentCommands)
                .accessibilityIdentifier("UITestSentCommands")
            ForEach(viewModel.rowInputs) { rowInput in
                EmbeddingRowInputView(rowInput: rowInput)
            }
        }
        .listStyle(.plain)
        .environmentObject(viewModel)
        .commandConfirmationAlert(viewModel.commandConfirmer)
        .onChange(of: viewModel.commandConfirmer.request?.id) { _, id in
            guard id != nil else { return }
            questionCount += 1
            finishSwitchCommandIfNeeded()
        }
    }

    private static func makeWidgets() -> [OpenHABWidget] {
        let button = makeWidget("button", type: .button, itemType: "Switch", state: "OFF")
        button.command = "ON"
        let holdButton = makeWidget("holdbutton", type: .button, itemType: "Switch", state: "OFF")
        holdButton.command = "ON"
        holdButton.releaseCommand = "OFF"
        holdButton.column = 2
        let grid = makeWidget("grid", type: .buttongrid, itemType: "Switch", state: "")
        grid.commandConfirmMessage = nil
        grid.widgets = [button, holdButton]

        let segments = makeWidget("segments", type: .switchWidget, itemType: "String", state: "A")
        segments.mappings = [
            OpenHABWidgetMapping(command: "A", label: "Mode A"),
            OpenHABWidgetMapping(command: "B", label: "Mode B")
        ]
        let hold = makeWidget("hold", type: .switchWidget, itemType: "Switch", state: "OFF")
        hold.mappings = [OpenHABWidgetMapping(command: "ON", label: "Hold me", releaseCommand: "OFF")]

        let date = makeWidget("date", type: .input, itemType: "DateTime", state: "2026-03-10T12:00:00.000+0000")
        date.inputHint = .date

        // With a value in its label, as servers send it.
        let slider = makeWidget("slider", type: .slider, itemType: "Dimmer", state: "20")
        slider.label = "slider [20 %]"

        let setpoint = makeWidget("setpoint", type: .setpoint, itemType: "Number:Temperature", state: "20 °C")
        setpoint.unit = "°C"

        let temperature = makeWidget("temperature", type: .colortemperaturepicker, itemType: "Number", state: "4000")
        temperature.minValue = 2000
        temperature.maxValue = 6500

        let selection = makeWidget("selection", type: .selection, itemType: "String", state: "A")
        selection.mappings = [
            OpenHABWidgetMapping(command: "A", label: "Scene A"),
            OpenHABWidgetMapping(command: "B", label: "Scene B")
        ]

        return [
            makeWidget("switch", type: .switchWidget, itemType: "Switch", state: "OFF"),
            setpoint,
            slider,
            makeWidget("color", type: .colorpicker, itemType: "Color", state: "120,100,100"),
            makeWidget("shutter", type: .switchWidget, itemType: "Rollershutter", state: "0"),
            makeWidget("text", type: .input, itemType: "String", state: "Hello"),
            date,
            segments,
            hold,
            temperature,
            selection,
            grid
        ]
    }

    private static func makeWidget(_ name: String,
                                   type: OpenHABWidget.WidgetType,
                                   itemType: String,
                                   state: String) -> OpenHABWidget {
        let widget = OpenHABWidget()
        widget.widgetId = name
        widget.id = name
        widget.type = type
        widget.label = name
        widget.visibility = true
        widget.minValue = 0
        widget.maxValue = 100
        widget.step = 1
        widget.commandConfirmMessage = "Really change \(name)?"
        widget.item = OpenHABItem(
            name: name,
            type: itemType,
            state: state,
            link: "",
            label: nil,
            groupType: nil,
            stateDescription: nil,
            commandDescription: nil,
            members: [],
            category: nil,
            options: nil
        )
        return widget
    }

    /// Lets the command to the switch succeed only once the question with the number in the
    /// environment is open. Its state stays OFF, as if the server sent no update.
    private func finishSwitchCommandIfNeeded() {
        guard ProcessInfo.processInfo.environment["UITestSwitchSucceedsDuringQuestion"] == String(questionCount),
              let version = viewModel.queuedCommands["switch"]?.version else { return }
        viewModel.trackerStatus = .connected
        viewModel.handleCommandSuccess(for: "switch", version: version)
    }
}
#endif
