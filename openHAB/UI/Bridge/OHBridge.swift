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

// Swift side of the host bridge protocol. The schema is docs/mainui-bridge/protocol.d.ts.

// MARK: - Envelope

struct OHBridgeHeader: Decodable {
    let type: String
    let id: String?
    let replyTo: String?
}

struct OHBridgeIncoming<Payload: Decodable>: Decodable {
    let payload: Payload
}

struct OHBridgeOutgoing<Payload: Encodable>: Encodable {
    let v = OHBridge.protocolVersion
    let type: String
    let id: String?
    let replyTo: String?
    let payload: Payload
}

struct OHBridgeEmpty: Codable {}

struct OHBridgeReplyError: Codable, Equatable {
    static let notReady = "not_ready"

    let code: String
    let message: String?
}

/// Only the parts of a reply the host acts on. `result` is left to the request that asked.
struct OHBridgeReply: Decodable {
    let ok: Bool
    let error: OHBridgeReplyError?
}

struct OHBridgeCredentialsReply: Encodable {
    private enum CodingKeys: String, CodingKey {
        case ok, result
    }

    let ok = true
    let result: OHBridgeCredentials?

    /// Encode a missing result as an explicit null, so the page can tell "none" from "no answer".
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ok, forKey: .ok)
        try container.encode(result, forKey: .result)
    }
}

struct OHBridgeCredentials: Encodable {
    let username: String
    let password: String
}

// MARK: - Startup data

struct OHBridgeHostInfo: Encodable {
    let `protocol` = OHBridge.protocolVersion
    let platform = "ios"
    let appVersion: String
    let features: [String]
    let initialHistory: [String]?
    let initialProps: [OHBridgeProps]?
    let layout: OHBridgeLayout
    /// The web view plays and records audio without a touch in the page first.
    let autoplay = true
}

/// What a page was opened with. The app never looks inside, it only keeps it and hands it back,
/// so it holds it as JSON text, the way it is saved, and sends it as the object it is.
struct OHBridgeProps: Codable, Equatable {
    private enum JSONValue: Codable {
        case null
        case bool(Bool)
        case number(Double)
        case string(String)
        case array([JSONValue])
        case object([String: JSONValue])

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                self = .null
            } else if let bool = try? container.decode(Bool.self) {
                self = .bool(bool)
            } else if let number = try? container.decode(Double.self) {
                self = .number(number)
            } else if let string = try? container.decode(String.self) {
                self = .string(string)
            } else if let array = try? container.decode([JSONValue].self) {
                self = .array(array)
            } else {
                self = try .object(container.decode([String: JSONValue].self))
            }
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .null: try container.encodeNil()
            case let .bool(bool): try container.encode(bool)
            case let .number(number): try container.encode(number)
            case let .string(string): try container.encode(string)
            case let .array(array): try container.encode(array)
            case let .object(object): try container.encode(object)
            }
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    let json: String

    init(json: String) {
        self.json = json
    }

    init(from decoder: any Decoder) throws {
        let value = try JSONValue(from: decoder)
        guard case .object = value else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "props must be an object"))
        }
        json = try String(bytes: Self.encoder.encode(value), encoding: .utf8) ?? WebRouteRestore.noProps
    }

    /// Text that isn't a JSON object goes out as an empty one, which is what a page opened with
    /// nothing passed to it gets.
    func encode(to encoder: any Encoder) throws {
        let value = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        guard let value, case .object = value else {
            try JSONValue.object([:]).encode(to: encoder)
            return
        }
        try value.encode(to: encoder)
    }
}

struct OHBridgeLayout: Codable, Equatable {
    struct Insets: Codable, Equatable {
        let top: Double
        let bottom: Double
    }

    let insets: Insets
    let navbarHeight: Double?
}

// MARK: - Web → host

struct OHBridgeHello: Decodable, Equatable {
    enum Impl: String, Decodable {
        case mainui, shim, other
    }

    let impl: Impl
    let version: String?
    let accepted: [String]
    let features: [String]
}

struct OHBridgeConnectionState: Decodable {
    let sseConnected: Bool
}

struct OHBridgeNavState: Codable, Equatable {
    let path: String
    let history: [String]
    let props: [OHBridgeProps]?
    let modal: Bool
}

struct OHBridgeNavbarState: Decodable, Equatable {
    struct Back: Decodable, Equatable {
        let label: String?
    }

    static let empty = OHBridgeNavbarState(title: "", titleInContent: false, hidden: false, back: nil, leading: [], trailing: [])

    let title: String
    let titleInContent: Bool
    let hidden: Bool
    /// Hidden because a card, popup or search covers the page, not because the page scrolled.
    var covered: Bool?
    /// The page has no navbar at all (`hideNavbar`, e.g. in kiosk mode), as opposed to one that scrolled away.
    var noNavbar: Bool?
    let back: Back?
    let leading: [OHBridgeNavbarAction]
    let trailing: [OHBridgeNavbarAction]

    /// Every button except back, in reading order.
    var actions: [OHBridgeNavbarAction] {
        leading + trailing
    }
}

struct OHBridgeNavbarAction: Decodable, Equatable, Identifiable {
    let id: String
    /// Empty for a button that only shows an icon.
    let label: String
    let icon: OHBridgeIcon?
    let disabled: Bool?
    /// Set on the voice button.
    var voice: OHBridgeVoice?

    /// What VoiceOver reads and UI tests find the button by: the label, or for an icon-only
    /// button its icon's name, e.g. "square list" for `f7:square_list`. The voice button's icon
    /// changes with its state, so it gets a fixed name.
    var accessibilityName: String {
        guard label.isEmpty else { return label }
        if voice != nil {
            return String(localized: "Voice")
        }
        guard let name = icon?.name else { return label }
        let glyph = name.split(separator: ":").last.map(String.init) ?? name
        return glyph.replacing("_", with: " ")
    }
}

/// What Main UI's voice dialog is doing.
struct OHBridgeVoice: Decodable, Equatable {
    /// offline, idle, triggered, listening, thinking or speaking.
    let state: String
    /// Waiting for the wake word.
    let wakeWord: Bool

    /// The page sends `voice.level` in these states.
    var followsLevel: Bool {
        state == "listening" || state == "speaking"
    }
}

struct OHBridgeVoiceLevel: Decodable {
    /// The microphone or speaker level, from 0 to 1.
    let level: Double
}

/// Who is signed in to Main UI, as the page reports it in `auth.state`.
struct OHBridgeAuthState: Decodable, Equatable {
    /// Nil while nobody is signed in.
    let user: OHBridgeUser?
    /// True when the server has no sign-in, so everybody may do everything.
    let noAuth: Bool?
}

struct OHBridgeUser: Decodable, Equatable {
    private enum CodingKeys: String, CodingKey { case name, roles }

    static let administratorRole = "administrator"

    let name: String
    let roles: [String]

    init(name: String, roles: [String]) {
        self.name = name
        self.roles = roles
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        roles = try container.decodeIfPresent([String].self, forKey: .roles) ?? []
    }
}

/// The sidebar types below, and the shim reading it, are not used by the iOS app: it builds its menu
/// itself (see `MainUIMenu`) and works without that part of the shim. All it still takes from the
/// page is `auth.state`.
struct OHBridgeMenuState: Decodable, Equatable {
    let sections: [OHBridgeMenuSection]
}

struct OHBridgeMenuSection: Decodable, Equatable, Identifiable {
    let id: String
    let title: String?
    let items: [OHBridgeMenuItem]
}

struct OHBridgeMenuItem: Decodable, Equatable, Identifiable {
    let id: String
    let label: String
    let footer: String?
    let icon: OHBridgeIcon?
    let path: String?
    let active: Bool?
    let children: [OHBridgeMenuItem]?
    let more: [OHBridgeMenuItem]?
}

/// Main UI's own icon strings: `f7:name`, `material:name`, `oh:set:name`, `iconify:set:name`, or
/// a bare openHAB icon name. `svg` only when there is no name to send.
struct OHBridgeIcon: Decodable, Equatable {
    let name: String?
    let md: String?
    let svg: String?
}

// MARK: - Host → web

struct OHBridgeNavigate: Encodable {
    let path: String
}

struct OHBridgeOpenModal: Encodable {
    let kind: OHBridgeModalKind
    let target: String
}

enum OHBridgeModalKind: String, Encodable {
    case popup, popover, sheet
}

/// A Main UI router command in its old `handleCommand` string form, as server-sent `ui:`
/// notification actions carry them: "navigate:/page/x", "popup:widget:y", "close", "back",
/// "reload".
enum OHBridgeCommand: Equatable {
    case navigate(String)
    case openModal(OHBridgeModalKind, target: String)
    case closeModals
    case back
    case reload

    /// Nil for anything with no bridge message, e.g. "notification:…", which the app shows itself.
    init?(_ command: String) {
        let trimmed = command.trimmingCharacters(in: .whitespaces)
        let verb = trimmed.split(separator: ":", maxSplits: 1).first.map(String.init) ?? trimmed
        let target = trimmed.count > verb.count ? String(trimmed.dropFirst(verb.count + 1)) : ""
        switch verb {
        case "navigate" where !target.isEmpty: self = .navigate(target)
        case "close": self = .closeModals
        case "back": self = .back
        case "reload": self = .reload
        default:
            guard let kind = OHBridgeModalKind(rawValue: verb), !target.isEmpty else { return nil }
            self = .openModal(kind, target: target)
        }
    }
}

struct OHBridgeActivate: Encodable {
    let id: String
}

// MARK: - Namespace

enum OHBridge {
    static let protocolVersion = 1
    /// Name of the WKScriptMessageHandler the page posts to.
    static let messageHandlerName = "OHBridge"

    /// Whether `url` is served from the origin described by `scheme`, `host` and `port`, as
    /// WebKit reports it (port 0 for the scheme's default).
    static func isSameOrigin(_ url: URL, scheme: String, host: String, port: Int) -> Bool {
        guard let urlScheme = url.scheme?.lowercased(), let urlHost = url.host?.lowercased() else { return false }
        let defaultPort = switch urlScheme {
        case "https": 443
        case "http": 80
        default: 0
        }
        return urlScheme == scheme.lowercased()
            && urlHost == host.lowercased()
            && (url.port ?? defaultPort) == (port == 0 ? defaultPort : port)
    }

    /// Whether `other` is served from the same origin as `url`. False when `other` has none.
    static func isSameOrigin(_ url: URL, _ other: URL?) -> Bool {
        guard let other, let scheme = other.scheme, let host = other.host else { return false }
        return isSameOrigin(url, scheme: scheme, host: host, port: other.port ?? 0)
    }
}

extension OHBridgeMenuState {
    /// The id the shim gives the sidebar's Administration section: the first path segment of its
    /// entries.
    static let administrationSectionID = "settings"
    /// The id the shim gives the block with the user's account, or the entry that signs in.
    static let accountSectionID = "account"
    /// The entry that signs the user in. Present only while Administration is locked.
    static let unlockItemID = "unlock"

    /// The Administration section of the sidebar, once the user is signed in.
    private var administrationSection: OHBridgeMenuSection? {
        sections.first { $0.id == Self.administrationSectionID }
    }

    /// What Administration lists once the user is signed in: the admin entries, then the user's
    /// account entry. None while it is locked.
    var administrationItems: [OHBridgeMenuItem] {
        let account = sections.first { $0.id == Self.accountSectionID }?.items ?? []
        return ((administrationSection?.items ?? []) + account).filter { $0.id != Self.unlockItemID }
    }

    /// What to call Administration: its own title once signed in, until then the label of the
    /// entry that signs in.
    var administrationTitle: String? {
        let title = administrationSection?.title ?? sections.lazy.flatMap(\.items).first { $0.id == Self.unlockItemID }?.label
        return title?.isEmpty == false ? title : nil
    }

    var isAdministrationLocked: Bool {
        sections.contains { $0.items.contains { $0.id == Self.unlockItemID } }
    }

    /// What the Main UI section lists. Administration has a section of its own, which takes the
    /// admin entries and the user's account, and stands for the unlock entry.
    var mainUISections: [OHBridgeMenuSection] {
        sections.compactMap { section in
            guard section.id != Self.administrationSectionID, section.id != Self.accountSectionID else { return nil }
            let items = section.items.filter { $0.id != Self.unlockItemID }
            return items.isEmpty ? nil : OHBridgeMenuSection(id: section.id, title: section.title, items: items)
        }
    }
}
