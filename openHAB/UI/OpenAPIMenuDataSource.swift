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
import OpenHABCore

/// The menu of the openHAB server of a connection, from its REST API.
struct OpenAPIMenuDataSource: MenuDataSource {
    private let service: OpenAPIService
    private let rootUrl: String

    init(connection: ConnectionInfo) throws {
        service = try OpenAPIService(connectionConfiguration: connection.configuration)
        rootUrl = connection.configuration.url
    }

    func fetchServer() async throws -> MainUIServer {
        try await MainUIServer(service.getRoot())
    }

    func fetchSitemaps() async throws -> [OpenHABSitemap] {
        try await service.openHABSitemaps()
    }

    func fetchTiles() async throws -> [OpenHABUiTile] {
        try await service.getUITiles()
    }

    func fetchPages() async throws -> [OpenHABUIPage] {
        try await service.getUIPages(rootUrl: rootUrl)
    }
}
