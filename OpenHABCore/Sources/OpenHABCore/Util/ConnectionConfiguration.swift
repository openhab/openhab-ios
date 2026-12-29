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

public struct ConnectionPayload: Codable {
    public var local: ConnectionConfiguration
    public var remote: ConnectionConfiguration
}

public struct ConnectionConfiguration: Hashable, Sendable, Codable, Equatable {
    private enum CodingKeys: String, CodingKey {
        case url, alwaysSendBasicAuth, ignoreSSL, supportsNotifications, priority, cloudUserId
        /// Legacy keys — decoded for migration from old JSON, never written
        case username, password
    }

    public var url: String
    public var username: String
    public var password: String
    public var alwaysSendBasicAuth: Bool
    public var ignoreSSL: Bool
    public var priority: Int // Lower is higher priority, 0 is primary
    public var supportsNotifications = false
    public var cloudUserId: String?

    public init(url: String, username: String, password: String, alwaysSendBasicAuth: Bool = false, ignoreSSL: Bool = false, supportsNotifications: Bool = false, priority: Int = 10) {
        self.url = ConnectionConfiguration.normalizeURL(url)
        self.username = username
        self.password = password
        self.alwaysSendBasicAuth = alwaysSendBasicAuth
        self.ignoreSSL = ignoreSSL
        self.priority = priority
        self.supportsNotifications = supportsNotifications
    }

    /// decodeIfPresent is used for every field that has a default so that stored data from older
    /// versions (missing those fields) decodes without throwing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawURL = try container.decode(String.self, forKey: .url)
        url = ConnectionConfiguration.normalizeURL(rawURL)
        // Legacy fields — read from old JSON during migration, empty string when absent
        username = try container.decodeIfPresent(String.self, forKey: .username) ?? ""
        password = try container.decodeIfPresent(String.self, forKey: .password) ?? ""
        alwaysSendBasicAuth = try container.decodeIfPresent(Bool.self, forKey: .alwaysSendBasicAuth) ?? false
        ignoreSSL = try container.decodeIfPresent(Bool.self, forKey: .ignoreSSL) ?? false
        supportsNotifications = try container.decodeIfPresent(Bool.self, forKey: .supportsNotifications) ?? false
        priority = try container.decodeIfPresent(Int.self, forKey: .priority) ?? 10
        cloudUserId = try container.decodeIfPresent(String.self, forKey: .cloudUserId)
    }

    /// 🔹 Normalize a URL (removes trailing slashes, trims spaces, redirects openHAB cloud)
    private static func normalizeURL(_ url: String) -> String {
        var cleanedURL = url.trimmingCharacters(in: .whitespacesAndNewlines) // Trim whitespace
        cleanedURL = uriWithoutTrailingSlashes(cleanedURL) // Remove trailing slashes

        return cleanedURL
    }

    /// Removes trailing slashes from a URL string
    private static func uriWithoutTrailingSlashes(_ url: String) -> String {
        var newUrl = url
        while newUrl.hasSuffix("/") {
            newUrl.removeLast()
        }
        return newUrl
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(url, forKey: .url)
        // username and password intentionally omitted — persisted in Keychain via CredentialsStore
        try container.encode(alwaysSendBasicAuth, forKey: .alwaysSendBasicAuth)
        try container.encode(ignoreSSL, forKey: .ignoreSSL)
        try container.encode(supportsNotifications, forKey: .supportsNotifications)
        try container.encode(priority, forKey: .priority)
        if let cloudUserId {
            try container.encode(cloudUserId, forKey: .cloudUserId)
        }
    }
}

extension ConnectionConfiguration {
    /// Decodes a `ConnectionConfiguration` from a keyed container with a role-specific default
    /// for `supportsNotifications`. Use this instead of `decodeIfPresent(_:forKey:)` when the
    /// caller knows whether the config is local (false) or remote (true), so that old stored data
    /// written before the field existed doesn't silently disable cloud/push paths.
    static func decode<K: CodingKey>(from container: KeyedDecodingContainer<K>,
                                     forKey key: K,
                                     defaultNotifications: Bool) throws -> ConnectionConfiguration? {
        guard container.contains(key) else { return nil }
        let nested = try container.nestedContainer(keyedBy: CodingKeys.self, forKey: key)
        var config = try ConnectionConfiguration(
            url: nested.decode(String.self, forKey: .url),
            username: nested.decodeIfPresent(String.self, forKey: .username) ?? "",
            password: nested.decodeIfPresent(String.self, forKey: .password) ?? "",
            alwaysSendBasicAuth: nested.decodeIfPresent(Bool.self, forKey: .alwaysSendBasicAuth) ?? false,
            ignoreSSL: nested.decodeIfPresent(Bool.self, forKey: .ignoreSSL) ?? false,
            supportsNotifications: nested.decodeIfPresent(Bool.self, forKey: .supportsNotifications) ?? defaultNotifications,
            priority: nested.decodeIfPresent(Int.self, forKey: .priority) ?? 10
        )
        config.cloudUserId = try nested.decodeIfPresent(String.self, forKey: .cloudUserId)
        return config
    }
}

public extension ConnectionConfiguration {
    /// The host component of the connection URL, if parseable.
    var host: String? {
        URL(string: url)?.host
    }

    /// URL suitable for diagnostics; credentials embedded in the URL are stripped.
    var publicLogURL: String {
        guard var components = URLComponents(string: url) else {
            return url
        }
        components.user = nil
        components.password = nil
        return components.string ?? url
    }

    /// Connection details safe to expose in diagnostics.
    var publicLogDescription: String {
        "url: \(publicLogURL), priority: \(priority), cloud: \(isCloudConnection), usernameConfigured: \(!username.isEmpty)"
    }

    /// Whether both a username and a password are set.
    var hasCredentials: Bool {
        !username.isEmpty && !password.isEmpty
    }

    /// Whether the username holds an openHAB API token. openHAB takes one as the username of
    /// Basic authentication, with an empty password, also when it does not allow Basic
    /// authentication with a username and password. A cloud knows nothing of these tokens.
    var hasAPIToken: Bool {
        password.isEmpty && username.hasPrefix("oh.") && !isCloudConnection
    }

    /// The `Authorization` header to send to the REST API of this connection's server without
    /// being asked, nil to send none. For images and videos see
    /// `preemptiveAuthorizationHeader(for:)`.
    ///
    /// Username and password only go out unasked to a cloud connection or if the user chose so:
    /// openHAB answers 401 to a username and password it does not accept, also where it would have
    /// let the request in without them. An API token always goes out.
    var preemptiveAuthorizationHeader: String? {
        hasAPIToken ? basicAuthHeader(username: username, password: password) : preemptiveCredentialsHeader
    }

    /// Username and password as an `Authorization` header, if they go out without being asked:
    /// to a cloud connection, or if the user chose so.
    private var preemptiveCredentialsHeader: String? {
        guard hasCredentials, isCloudConnection || alwaysSendBasicAuth else { return nil }
        return basicAuthHeader(username: username, password: password)
    }

    /// Whether this connection is to an openHAB Cloud instance.
    /// Currently determined by the "openHAB Cloud Service" user preference (`supportsNotifications`).
    var isCloudConnection: Bool {
        supportsNotifications
    }

    /// The `Authorization` header to send without being asked with a request that is not to the
    /// REST API and may go to another server, such as an image or a video: nil unless
    /// `requestURL` is on this connection's host. A cloud also serves the user's openHAB from
    /// hosts below its own, e.g. home.myopenhab.org.
    ///
    /// An API token never goes with these: the image proxy of openHAB hands the header on to the
    /// camera, in place of the camera's own credentials, so the image fails and the token ends up
    /// at the camera.
    ///
    /// A server elsewhere that asks for credentials gets them for a video
    /// (`HTTPClientDelegate.handleBasicAuth`), but not for an image, where the challenge is only
    /// answered on the connection's host (`credentialForMatchedHost`).
    func preemptiveAuthorizationHeader(for requestURL: URL?) -> String? {
        guard let host = URL(string: url)?.host()?.lowercased(),
              let requestHost = requestURL?.host()?.lowercased(),
              requestHost == host || (isCloudConnection && requestHost.hasSuffix(".\(host)"))
        else { return nil }
        return preemptiveCredentialsHeader
    }
}

extension ConnectionConfiguration: CustomStringConvertible {
    public var description: String {
        "url: \(url), user: \(username)"
    }
}
