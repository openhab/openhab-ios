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

import Foundation

/// Immutable snapshot of widget values required for row rendering.
public struct WidgetDisplayState: Sendable, Equatable {
    public let widgetId: String
    public let labelText: String
    public let labelValue: String?
    public let effectiveState: String
    public let isOn: Bool
    public let adjustedValue: Double
    public let minValue: Double
    public let maxValue: Double
    public let step: Double
    public let switchSupport: Bool
    public let hasLinkedPage: Bool
    public let readOnly: Bool
    public let mappings: [OpenHABWidgetMapping]
    public let hasPressReleaseMappings: Bool
    public let selectedIndex: Int?
    public let selectedLabel: String?
    /// The question to ask before a command of this widget is sent, `nil` when none is needed.
    public let commandConfirmMessage: String?

    public var needsConfirmation: Bool {
        !commandConfirmMessage.isNilOrEmpty
    }

    public init(widgetId: String,
                labelText: String,
                labelValue: String?,
                effectiveState: String,
                isOn: Bool,
                adjustedValue: Double,
                minValue: Double,
                maxValue: Double,
                step: Double,
                switchSupport: Bool,
                hasLinkedPage: Bool,
                readOnly: Bool,
                mappings: [OpenHABWidgetMapping],
                hasPressReleaseMappings: Bool,
                selectedIndex: Int?,
                selectedLabel: String?,
                commandConfirmMessage: String? = nil) {
        self.widgetId = widgetId
        self.labelText = labelText
        self.labelValue = labelValue
        self.effectiveState = effectiveState
        self.isOn = isOn
        self.adjustedValue = adjustedValue
        self.minValue = minValue
        self.maxValue = maxValue
        self.step = step
        self.switchSupport = switchSupport
        self.hasLinkedPage = hasLinkedPage
        self.readOnly = readOnly
        self.mappings = mappings
        self.hasPressReleaseMappings = hasPressReleaseMappings
        self.selectedIndex = selectedIndex
        self.selectedLabel = selectedLabel
        self.commandConfirmMessage = commandConfirmMessage
    }

    /// Press and release cannot be confirmed: the alert would interrupt the press. Such a button
    /// does nothing while the widget has a confirmation message, like in BasicUI.
    public func isPressReleaseBlocked(for mapping: OpenHABWidgetMapping) -> Bool {
        needsConfirmation && mapping.hasPressReleaseBehavior
    }

    /// The server's label with its number replaced, so "30 %" becomes "33 %".
    public func labelValue(showing value: Double) -> String? {
        guard let labelValue, let match = labelValue.firstMatch(of: /-?\d+(?<separator>[.,])?\d*/) else { return nil }
        var text = value.valueText(step: step)
        if match.output.separator == "," {
            text = text.replacingOccurrences(of: ".", with: ",")
        }
        return labelValue.replacingCharacters(in: match.range, with: text)
    }
}
