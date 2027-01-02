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
import Observation

/// Asks the user before a command is sent, for widgets whose sitemap definition sets `confirmCmd`.
///
/// Rows run their action through ``run(confirming:onCancel:action:)``. Without a message the action
/// runs right away. With one it is held as ``request`` until the page's alert calls
/// ``confirm(_:)`` or ``cancel(_:)``.
@MainActor
@Observable
public final class CommandConfirmer {
    public struct Request: Identifiable {
        public let id = UUID()
        public let message: String
        fileprivate let onConfirm: () -> Void
        fileprivate let onCancel: () -> Void
    }

    public private(set) var request: Request?

    /// Whether the alert is shown. The alert sets this to `false` when it closes, before or after
    /// its button's action runs, so the action gets the request passed in instead of reading it here.
    public var isPresented: Bool {
        get { request != nil }
        set {
            if !newValue {
                request = nil
            }
        }
    }

    public init() {}

    /// - Parameters:
    ///   - message: The widget's `commandConfirmMessage`; `nil` or empty runs `action` right away.
    ///   - detail: Shown on a line below `message`, such as the old and the new value.
    ///   - onCancel: Puts back what the control showed before.
    public func run(confirming message: String?,
                    detail: String? = nil,
                    onCancel: @escaping () -> Void = {},
                    action: @escaping () -> Void) {
        guard let message, !message.isEmpty else {
            action()
            return
        }
        // The alert blocks the page and keeps the request it was opened with, so an open question
        // stays and a new one, which can only come from a late callback, counts as cancelled.
        guard request == nil else {
            onCancel()
            return
        }
        let fullMessage = [message, detail].compactMap(\.self).joined(separator: "\n")
        request = Request(message: fullMessage, onConfirm: action, onCancel: onCancel)
    }

    public func confirm(_ request: Request) {
        close(request)
        request.onConfirm()
    }

    public func cancel(_ request: Request) {
        close(request)
        request.onCancel()
    }

    private func close(_ request: Request) {
        guard self.request?.id == request.id else { return }
        self.request = nil
    }
}
