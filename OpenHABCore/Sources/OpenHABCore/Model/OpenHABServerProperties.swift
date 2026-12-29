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

public struct OpenHABServerProperties: Decodable, Sendable {
    struct RuntimeInfo: Decodable {
        /// The version of openHAB, e.g. "5.2.4".
        let version: String?
    }

    /// The version of the REST API, e.g. "8". For the version of openHAB see `openHABVersion`.
    public let version: String?
    let links: [OpenHABLink]
    var runtimeInfo: RuntimeInfo?

    public var habPanelUrl: String? {
        linkUrl(byType: "habpanel")
    }

    /// The REST endpoints this server offers, e.g. "items", "rules", "auth". The root resource
    /// lists each as a link of that type.
    public var linkTypes: Set<String> {
        Set(links.compactMap(\.type))
    }

    public func linkUrl(byType type: String?) -> String? {
        if let index = links.firstIndex(where: { $0.type == type }) {
            links[index].url
        } else {
            nil
        }
    }
}

extension OpenHABServerProperties {
    init(_ rootBean: Components.Schemas.RootBean) {
        self.init(
            version: rootBean.version,
            links: rootBean.links?.compactMap { OpenHABLink($0) } ?? [],
            runtimeInfo: rootBean.runtimeInfo.map { .init(version: $0.version) }
        )
    }
}

public extension OpenHABServerProperties {
    /// The version of openHAB. Nil if the server does not say.
    var openHABVersion: OpenHABVersion? {
        runtimeInfo?.version.flatMap { OpenHABVersion($0) }
    }
}
