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

import OpenHABCore
import SwiftUI

private struct CommandConfirmationAlert: ViewModifier {
    @Bindable var confirmer: CommandConfirmer

    func body(content: Content) -> some View {
        content.alert(
            "Confirm",
            isPresented: $confirmer.isPresented,
            presenting: confirmer.request
        ) { request in
            Button("Cancel", role: .cancel) { confirmer.cancel(request) }
            Button("Confirm") { confirmer.confirm(request) }
        } message: { request in
            Text(request.message)
        }
    }
}

extension View {
    /// Shows the alert for commands held by `confirmer`.
    func commandConfirmationAlert(_ confirmer: CommandConfirmer) -> some View {
        modifier(CommandConfirmationAlert(confirmer: confirmer))
    }
}
