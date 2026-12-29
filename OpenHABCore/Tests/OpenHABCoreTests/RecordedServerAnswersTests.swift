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
import HTTPTypes
import OpenAPIRuntime
import OpenHABCore
import Testing

/// What real servers answered, recorded from a fresh installation of each release with the same
/// four pages: `Resources/openhab-<version>-root.json` is `GET /rest/` and
/// `Resources/openhab-<version>-pages.json` is `GET /rest/ui/components/ui:page`.
///
/// To add a release, start it, save both answers and add it to `servers`.
@Suite("Answers recorded from openHAB releases")
struct RecordedServerAnswersTests {
    struct Server: Sendable, CustomTestStringConvertible {
        let release: String
        let version: OpenHABVersion
        let restAPIVersion: Int

        var testDescription: String {
            "openHAB \(release)"
        }
    }

    static let servers = [
        Server(release: "3.4.5", version: OpenHABVersion(major: 3, minor: 4), restAPIVersion: 5),
        Server(release: "4.3.11", version: OpenHABVersion(major: 4, minor: 3), restAPIVersion: 8),
        Server(release: "5.0.3", version: OpenHABVersion(major: 5, minor: 0), restAPIVersion: 8),
        Server(release: "5.1.4", version: OpenHABVersion(major: 5, minor: 1), restAPIVersion: 8),
        Server(release: "5.2.4", version: OpenHABVersion(major: 5, minor: 2), restAPIVersion: 8)
    ]

    /// A service whose client gets the recorded answer of `server` named `name`.
    private func service(answering name: String, of server: Server) throws -> OpenAPIService {
        let url = try #require(Bundle.module.url(forResource: "openhab-\(server.release)-\(name)", withExtension: "json"))
        let answer = try Data(contentsOf: url)
        let transport = TestClientTransport { _, _, _, _ in
            (HTTPResponse(status: .ok, headerFields: [.contentType: "application/json"]), HTTPBody(answer))
        }
        return try OpenAPIService(client: Client(serverURL: URL(validatingOpenAPIServerURL: "/rest"), transport: transport))
    }

    /// The menu offers the chat by the version of openHAB, which is not that of its REST API:
    /// openHAB 4.3 to 5.2 all have version 8 of the API.
    @Test("Tells the version of openHAB and that of its REST API", arguments: servers)
    func root(server: Server) async throws {
        let service = try service(answering: "root", of: server)
        let properties = try await service.getRoot()
        #expect(properties.openHABVersion == server.version)
        #expect(try await service.getRootVersion() == server.restAPIVersion)
        #expect(properties.linkTypes.isSuperset(of: ["sitemaps", "items", "ui", "auth"]))
    }

    /// With all that these servers send: a time zone without a colon, an `order` saved as the
    /// number 20 that comes back as 20.0, and widgets in the slots of a page.
    @Test("Lists the pages of the sidebar in their order", arguments: servers)
    func pages(server: Server) async throws {
        let pages = try await service(answering: "pages", of: server).getUIPages(rootUrl: "http://192.168.2.10:8080")
        #expect(pages.map(\.uid) == ["first", "second", "last"])
        #expect(pages.map(\.label) == ["First", "Second", "Last, no order"])
        #expect(pages.map(\.order) == [10, 20, OpenHABUIPage.defaultOrder])
        #expect(pages.map(\.icon) == ["", "f7:house", ""])
    }
}
