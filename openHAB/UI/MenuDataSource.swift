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

/// Where `MenuDataService` gets the parts of the menu from. The service decides when to load,
/// what a failure means and what the menu shows; the source only answers.
@MainActor
protocol MenuDataSource {
    /// What the server says about itself: its version and endpoints.
    func fetchServer() async throws -> MainUIServer
    func fetchSitemaps() async throws -> [OpenHABSitemap]
    func fetchTiles() async throws -> [OpenHABUiTile]
    /// The Main UI pages of the sidebar. Throws `OpenAPIServiceError.unAuthorized` when the
    /// server refuses the sign-in.
    func fetchPages() async throws -> [OpenHABUIPage]
}
