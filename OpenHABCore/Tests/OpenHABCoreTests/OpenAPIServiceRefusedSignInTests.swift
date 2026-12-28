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

/// The menu says in place of a part that the server refused the sign-in for it, so every part
/// has to tell a 401 from any other failure.
@Suite("OpenAPIService tells a refused sign-in from other failures")
struct OpenAPIServiceRefusedSignInTests {
    /// A part of the menu, by the request that loads it.
    enum Part: String, CaseIterable, Sendable {
        case sitemaps, tiles, pages

        func load(from service: OpenAPIService) async throws {
            switch self {
            case .sitemaps: _ = try await service.openHABSitemaps()
            case .tiles: _ = try await service.getUITiles()
            case .pages: _ = try await service.getUIPages(rootUrl: "http://192.168.2.10:8080")
            }
        }
    }

    private func service(answering status: HTTPResponse.Status) throws -> OpenAPIService {
        let transport = TestClientTransport { _, _, _, _ in
            (
                HTTPResponse(status: status, headerFields: [.contentType: "application/json"]),
                HTTPBody(#"{"error":{"message":"Invalid credentials","http-code":\#(status.code)}}"#)
            )
        }
        return try OpenAPIService(client: Client(serverURL: URL(validatingOpenAPIServerURL: "/rest"), transport: transport))
    }

    @Test("401 is a refused sign-in", arguments: Part.allCases)
    func unauthorized(part: Part) async throws {
        let service = try service(answering: .unauthorized)
        await #expect {
            try await part.load(from: service)
        } throws: { error in
            guard case OpenAPIServiceError.unAuthorized = error else { return false }
            return true
        }
    }

    @Test("Any other answer than 200 is an error with its status", arguments: Part.allCases)
    func otherStatus(part: Part) async throws {
        let service = try service(answering: .notFound)
        await #expect {
            try await part.load(from: service)
        } throws: { error in
            guard case let OpenAPIServiceError.undocumented(status, _) = error else { return false }
            return status == 404
        }
    }
}
