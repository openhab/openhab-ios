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

import CommonUI
import OpenHABCore
import os.log
import SwiftUI

private struct DateInputRowConfig {
    let input: InputRowInput
    let confirmer: CommandConfirmer
    let onSendCommand: (String) -> Void
}

@MainActor
private func makeDateInputRowContent(_ config: DateInputRowConfig) -> DateInputRowContent {
    DateInputRowContent(
        input: config.input,
        iconInput: config.input.icon,
        inputHint: config.input.inputHint,
        confirmer: config.confirmer
    ) { command in
        config.onSendCommand(command)
    }
}

private struct DateInputRowContent: View {
    let input: InputRowInput
    let iconInput: RowIconInput
    let inputHint: OpenHABWidget.InputHint
    let confirmer: CommandConfirmer
    let onSendCommand: (String) -> Void

    @State private var suppressSendingNewValue = false
    @State private var suppressNextServerSync = false
    @State private var selectedDate = Date.distantPast
    @State private var cancelCount = 0

    private let logger = Logger(subsystem: "org.openhab", category: "WidgetDatePickerInputView")

    private var datePickerComponents: DatePickerComponents {
        switch inputHint {
        case .date: .date
        case .time: .hourAndMinute
        case .dateTime: [.date, .hourAndMinute]
        default: [.date, .hourAndMinute]
        }
    }

    var body: some View {
        let displayState = input.displayState
        RowViewWithIcon(input: input) {
            if !displayState.labelText.isEmpty {
                let labelText = displayState.labelText
                Text(labelText)
                    .ohTextToken(.rowLabel)
                    .foregroundStyle(input.labelColor.isEmpty ? .primary : Color(fromString: input.labelColor))
            }

            Spacer()

            DatePicker(
                selection: $selectedDate,
                displayedComponents: datePickerComponents
            ) {
                EmptyView()
            }
            .onChange(of: selectedDate) { _, newDate in
                guard !suppressSendingNewValue else {
                    suppressSendingNewValue = false
                    return
                }
                confirmer.run(
                    confirming: displayState.commandConfirmMessage,
                    onCancel: { cancelCount += 1 },
                    action: { sendDateCommand(newDate) }
                )
            }
            .disabled(input.readOnly)
        }
        .onAppear {
            showServerDate(displayState.effectiveState)
        }
        .onChange(of: cancelCount) {
            showServerDate(displayState.effectiveState)
        }
        .onChange(of: displayState.effectiveState) { _, newState in
            guard !suppressNextServerSync else {
                suppressNextServerSync = false
                return
            }
            showServerDate(newState)
        }
    }

    private func showServerDate(_ state: String) {
        let newDate = try? Date(state, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        programmaticallySetDate(newDate ?? Date.now)
    }

    private func programmaticallySetDate(_ newDate: Date) {
        suppressSendingNewValue = selectedDate != newDate
        selectedDate = newDate
    }

    private func sendDateCommand(_ date: Date) {
        let command = date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current))
        logger.info("Sending date command: \(command)")
        suppressNextServerSync = true
        onSendCommand(command)
    }
}

struct DatePickerInputRowView: View {
    let input: InputRowInput
    @EnvironmentObject var viewModel: SitemapPageViewModel

    var body: some View {
        makeDateInputRowContent(
            DateInputRowConfig(
                input: input,
                confirmer: viewModel.commandConfirmer
            ) { command in
                guard let itemName = input.itemName else { return }
                viewModel.sendCommand(command, for: itemName)
            }
        )
    }
}

#if DEBUG
#Preview {
    let widget = PreviewConstants.openHABSitemapPage!.widgets[13]
    VStack {
        DatePickerInputRowView(input: InputRowInput.from(widget: widget))
            .padding()
        Spacer()
    }
    .environmentObject(SitemapPageViewModel())
}
#endif
