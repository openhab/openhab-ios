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

#if DEBUG
import Foundation
import OpenHABCore

/// The `UITestServer` launch environment: `{"version":"5.0.0","endpoints":["items"],"pages":[{"uid":"kitchen","label":"Kitchen","visibleTo":["role:user"]}]}`.
struct UITestServerFixture: Decodable {
    struct Page: Decodable {
        let uid: String
        let label: String
        let icon: String?
        let visibleTo: [String]?
    }

    struct Sitemap: Decodable {
        let name: String
        let label: String
        let icon: String?
    }

    let version: String?
    let endpoints: [String]
    let pages: [Page]?
    /// Sitemaps for the menu to list. The sitemap itself is still loaded from the active connection.
    let sitemaps: [Sitemap]?
    /// Whether the server refuses the sign-in: for the pages, sitemaps and tiles.
    let refusesSignIn: Bool?

    init?(json: String) {
        guard let fixture = try? JSONDecoder().decode(Self.self, from: Data(json.utf8)) else { return nil }
        self = fixture
    }
}

/// Answers for the server a UI test describes, so that UI tests need no server. The menu loads
/// from it the way it loads from a real one, so a refused sign-in is the error a server gives.
struct UITestMenuDataSource: MenuDataSource {
    let fixture: UITestServerFixture

    func fetchServer() -> MainUIServer {
        MainUIServer(version: fixture.version.flatMap { OpenHABVersion($0) }, endpoints: Set(fixture.endpoints))
    }

    func fetchSitemaps() throws -> [OpenHABSitemap] {
        try signIn()
        return (fixture.sitemaps ?? []).map { OpenHABSitemap(name: $0.name, icon: $0.icon ?? "", label: $0.label, link: "", page: nil) }
    }

    func fetchTiles() throws -> [OpenHABUiTile] {
        try signIn()
        return []
    }

    func fetchPages() throws -> [OpenHABUIPage] {
        try signIn()
        return (fixture.pages ?? []).enumerated().map { index, page in
            OpenHABUIPage(
                uid: page.uid,
                label: page.label,
                icon: page.icon ?? "",
                order: OpenHABUIPage.defaultOrder + index,
                url: "/page/\(page.uid)",
                visibleTo: page.visibleTo ?? []
            )
        }
    }

    /// Throws what a server that refuses the sign-in answers with.
    private func signIn() throws {
        if fixture.refusesSignIn == true {
            throw OpenAPIServiceError.unAuthorized
        }
    }
}
#endif
