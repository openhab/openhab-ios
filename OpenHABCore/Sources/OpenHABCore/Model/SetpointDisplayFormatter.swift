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

public enum SetpointDisplayFormatter {
    /// Use a stable dot-decimal locale for platforms that intentionally avoid
    /// locale-aware formatting until all number controls are migrated together.
    public static let dotDecimalLocale = Locale(identifier: "en_US_POSIX")

    // swiftlint:disable:next function_parameter_count
    public static func text(labelValue: String?,
                            localValue: Double?,
                            serverValue: Double,
                            minValue: Double,
                            step: Double,
                            unit: String?,
                            numberPattern: String?,
                            locale: Locale) -> String {
        if localValue == nil, let labelValue, !labelValue.isEmpty {
            return labelValue
        }

        let resolvedValue = (localValue ?? serverValue).isFinite ? (localValue ?? serverValue) : minValue

        if let numberPattern, !numberPattern.isEmpty {
            let formatted = NumberState(
                value: resolvedValue,
                unit: unit,
                format: numberPattern
            ).toString(locale: locale)
            if !formatted.isEmpty {
                return formatted
            }
        }

        let fallback = resolvedValue.valueText(step: step)
        if let unit, !unit.isEmpty {
            return "\(fallback) \(unit)"
        }
        return fallback
    }

    /// The old and the new value for a confirmation, such as "20.0 °C → 20.5 °C". Both are formatted
    /// the same way, since the server may use another locale for the label.
    ///
    /// A `state` that is no number, such as `NULL`, has no old value, so its label is shown instead.
    public static func changeText(from oldValue: Double, // swiftlint:disable:this function_parameter_count
                                  to newValue: Double,
                                  state: String,
                                  labelValue: String?,
                                  step: Double,
                                  unit: String?,
                                  numberPattern: String?,
                                  locale: Locale) -> String {
        func formatted(_ value: Double) -> String {
            text(
                labelValue: nil,
                localValue: value,
                serverValue: value,
                minValue: value,
                step: step,
                unit: unit,
                numberPattern: numberPattern,
                locale: locale
            )
        }

        let hasOldValue = state.split(separator: " ").first.flatMap { Double($0) }?.isFinite ?? false
        let label = labelValue.isNilOrEmpty ? "-" : labelValue.orEmpty
        return "\(hasOldValue ? formatted(oldValue) : label) → \(formatted(newValue))"
    }
}
