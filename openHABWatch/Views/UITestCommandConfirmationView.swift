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
import CommonUI
import OpenHABCore
import SwiftUI

/// Rows with a confirmation message, for `CommandConfirmationWatchUITests`. The first line lists
/// the commands that were sent instead of sending them.
struct UITestCommandConfirmationView: View {
    @State private var userData = UserData(preview: true)
    @State private var widgets = Self.makeWidgets()
    @State private var sent: [String] = []

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack {
                    Text(sent.isEmpty ? "none" : sent.joined(separator: " "))
                        .accessibilityIdentifier("UITestSentCommands")
                    ForEach(widgets) { widget in
                        WidgetRowView(widget: widget)
                    }
                }
            }
        }
        .environment(userData)
        .commandConfirmationAlert(userData.commandConfirmer)
        .onAppear {
            for widget in widgets {
                widget.sendCommand = { _, command in sent.append(command.orEmpty) }
            }
        }
    }

    private static func makeWidgets() -> [OpenHABWidget] {
        let widgets = [
            PreviewWidgetFactory.switchWidget(label: "Lamp"),
            PreviewWidgetFactory.colorpicker(label: "Color"),
            PreviewWidgetFactory.segmented(
                label: "Mode",
                mappings: ["One", "Two", "Three"].map { OpenHABWidgetMapping(command: $0.uppercased(), label: $0) },
                selectedState: "ONE"
            ),
            PreviewWidgetFactory.rollershutter(label: "Blinds"),
            PreviewWidgetFactory.selection(label: "Preset", options: [("A", "A"), ("B", "B")]),
            PreviewWidgetFactory.setpoint(label: "Heating", value: 20, step: 0.5, unit: "°C")
        ]
        for (index, widget) in widgets.enumerated() {
            widget.widgetId = "confirm-\(index)"
            widget.id = widget.widgetId
            widget.commandConfirmMessage = "Really?"
        }
        return widgets
    }
}
#endif
