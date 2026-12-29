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
import SFSafeSymbols

// What Main UI's sidebar offers, rebuilt natively so the menu needs nothing from the page. It
// follows Main UI's own rules (`App.vue`, `js/admin-menu.ts`): pinned pages from the page list,
// the administration entries gated on the endpoints the server offers, and the signed-in user.

/// What the server told us about itself in `GET /rest/`.
struct MainUIServer: Equatable, Sendable {
    /// The version of openHAB.
    let version: OpenHABVersion?
    /// The endpoints it offers, e.g. "items", "rules", "auth".
    let endpoints: Set<String>

    /// Without the `auth` endpoint nobody can sign in, so everybody is an administrator.
    var requiresSignIn: Bool {
        endpoints.contains("auth")
    }

    /// The chat page the menu opens came with openHAB 5.2.
    var hasChat: Bool {
        guard let version else { return false }
        return version >= OpenHABVersion(major: 5, minor: 2)
    }

    init(version: OpenHABVersion?, endpoints: Set<String>) {
        self.version = version
        self.endpoints = endpoints
    }

    init(_ properties: OpenHABServerProperties) {
        self.init(version: properties.openHABVersion, endpoints: properties.linkTypes)
    }
}

/// What the user can do in Main UI.
enum MainUIAccess: Equatable {
    /// The server has no sign-in.
    case open
    /// The server has sign-in and the page has not said yet who is signed in. Like signed out for
    /// what shows, but without offering to sign in: the user may be signed in already.
    case resolving
    case signedOut
    case signedIn(OHBridgeUser)

    var isAdministrator: Bool {
        switch self {
        case .open: true
        case .resolving, .signedOut: false
        case let .signedIn(user): user.roles.contains(OHBridgeUser.administratorRole)
        }
    }

    /// - Parameters:
    ///   - server: Nil until `GET /rest/` has been read, when nothing can be said yet.
    ///   - auth: What the page reported. Nil counts as signed out; use `init(server:status:)` to
    ///     tell that the page has not said yet.
    init?(server: MainUIServer?, auth: OHBridgeAuthState?) {
        self.init(server: server, status: auth.map(MainUIAuthStatus.known) ?? .gaveUp)
    }

    /// - Parameters:
    ///   - server: Nil until `GET /rest/` has been read, when nothing can be said yet.
    ///   - status: What is known about who is signed in on the origin in use.
    init?(server: MainUIServer?, status: MainUIAuthStatus) {
        guard let server else { return nil }
        guard server.requiresSignIn else {
            self = .open
            return
        }
        switch status {
        case .unknown:
            self = .resolving
        case .gaveUp:
            self = .signedOut
        case let .known(auth):
            if auth.noAuth == true {
                self = .open
            } else if let user = auth.user {
                self = .signedIn(user)
            } else {
                self = .signedOut
            }
        }
    }

    /// Whether a page limited to `visibleTo` shows. Such a page only ever shows to fewer users than
    /// one without, so nobody who is signed out sees it.
    func canSee(visibleTo: [String]) -> Bool {
        guard !visibleTo.isEmpty else { return true }
        switch self {
        case .open: return true
        case .resolving, .signedOut: return false
        case let .signedIn(user):
            return visibleTo.contains("user:\(user.name)") || user.roles.contains { visibleTo.contains("role:\($0)") }
        }
    }
}

/// One entry that opens a Main UI page.
struct MainUIMenuEntry: Identifiable, Equatable {
    let id: String
    let label: String
    let symbol: SFSymbol
    /// The Main UI route, with the trailing slash it declares.
    let path: String
}

enum MainUIMenu {
    static let chatRoute = "/chat/"
    static let aboutRoute = "/about/"
    /// Main UI signs the user in from here when nobody is, and shows the profile when somebody is.
    static let profileRoute = "/profile/"

    static let aboutEntry = MainUIMenuEntry(
        id: "about",
        label: String(localized: "Help & About"),
        symbol: .questionmarkCircle,
        path: aboutRoute
    )

    /// The pinned pages `access` shows, in the order Main UI lists them.
    static func pinnedPages(_ pages: [OpenHABUIPage], access: MainUIAccess?) -> [OpenHABUIPage] {
        guard let access else { return pages.filter(\.visibleTo.isEmpty) }
        return pages.filter { access.canSee(visibleTo: $0.visibleTo) }
    }

    static func chatEntry(server: MainUIServer?) -> MainUIMenuEntry? {
        guard server?.hasChat == true else { return nil }
        return MainUIMenuEntry(
            id: "chat",
            label: String(localized: "Chat"),
            symbol: .bubbleLeftAndBubbleRight,
            path: chatRoute
        )
    }

    /// What Administration lists for an administrator. Each entry is there when the endpoints it
    /// works on are.
    static func administrationEntries(server: MainUIServer) -> [MainUIMenuEntry] {
        let endpoints = server.endpoints
        var entries: [MainUIMenuEntry] = []
        if !endpoints.isDisjoint(with: ["things", "items", "ui", "rules"]) {
            entries.append(MainUIMenuEntry(
                id: "settings",
                label: String(localized: "Settings"),
                symbol: .gearshape,
                path: "/settings/"
            ))
        }
        if endpoints.contains("addons") {
            entries.append(MainUIMenuEntry(
                id: "addons",
                label: String(localized: "Add-on Store"),
                symbol: .squareAndArrowDown,
                path: "/addons/"
            ))
        }
        if endpoints.contains("ui") {
            entries.append(MainUIMenuEntry(
                id: "developer",
                label: String(localized: "Developer Tools"),
                symbol: .hammer,
                path: "/developer/"
            ))
        }
        return entries
    }
}
