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

import Foundation

/// A UI page registered in the openHAB `ui:page` namespace.
/// Only pages with `sidebar: true` in their config are shown in the navigation menu.
public struct OpenHABUIPage: Sendable {
    /// What Main UI sorts a page by when it has no `order`.
    public static let defaultOrder = 1000

    public let uid: String
    public let label: String
    public let icon: String
    public let order: Int
    public let url: String
    /// `role:<role>` and `user:<name>` entries the page is limited to. Empty for a page everyone sees.
    public let visibleTo: [String]

    public init(uid: String, label: String, icon: String, order: Int, url: String, visibleTo: [String] = []) {
        self.uid = uid
        self.label = label
        self.icon = icon
        self.order = order
        self.url = url
        self.visibleTo = visibleTo
    }
}

extension OpenHABUIPage {
    /// Nil for a component that is no page of the sidebar.
    ///
    /// `config` holds what the user saved in Main UI, with whatever type it has there: its form
    /// saves an `order` as a string, its code editor what was typed, often a number.
    init?(_ component: Components.Schemas.RootUIComponent, rootUrl: String) {
        guard let uid = component.uid, !uid.isEmpty,
              let config = component.config?.additionalProperties.value,
              config["sidebar"] as? Bool == true
        else { return nil }

        var visibleTo: [String] = []
        if let limit = config["visibleTo"] ?? nil {
            // Left out if it cannot be read: showing the page to everyone would be wrong.
            guard let entries = limit as? [Any?] else { return nil }
            visibleTo = entries.compactMap { $0 as? String }
            guard visibleTo.count == entries.count else { return nil }
        }

        self.init(
            uid: uid,
            label: config["label"] as? String ?? uid,
            icon: config["icon"] as? String ?? "",
            order: config["order"] as? Int ?? (config["order"] as? String).flatMap { Int($0) } ?? Self.defaultOrder,
            // The Main UI SPA uses Framework7 history mode (pushState).
            // browser-history-root is set to the server origin, so routes resolve
            // as {rootUrl}/page/{uid} — no /ui/ prefix, no hash fragment.
            url: "\(rootUrl.removeTrailingSlashes())/page/\(uid)",
            visibleTo: visibleTo
        )
    }
}
