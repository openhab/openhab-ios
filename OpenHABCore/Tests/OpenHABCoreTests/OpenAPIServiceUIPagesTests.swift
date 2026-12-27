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

@Suite("OpenAPIService.getUIPages")
struct OpenAPIServiceUIPagesTests {
    private let rootUrl = "http://192.168.2.10:8080"

    private func pages(answering json: String, status: HTTPResponse.Status = .ok) async throws -> [OpenHABUIPage] {
        let transport = TestClientTransport { request, _, _, operationID in
            #expect(operationID == "getRegisteredUIComponentsInNamespace")
            let components = URLComponents(string: request.path ?? "")
            #expect(components?.path == "/ui/components/ui:page")
            // The summary has no `config`, so none of the pages would show.
            #expect(components?.queryItems == nil)
            return (HTTPResponse(status: status, headerFields: [.contentType: "application/json"]), HTTPBody(json))
        }
        let client = try Client(serverURL: URL(validatingOpenAPIServerURL: "/rest"), transport: transport)
        return try await OpenAPIService(client: client).getUIPages(rootUrl: rootUrl)
    }

    /// With all a server sends: widgets in slots, numbers and lists in a config, a time zone
    /// without a colon.
    @Test("Lists the pages of the sidebar in their order")
    func sidebarPages() async throws {
        let pages = try await pages(answering: """
        [
          {"editable":true,"uid":"last","tags":[],"props":{"parameters":[],"parameterGroups":[]},
           "timestamp":"2025-12-26T13:36:09.000+0100","component":"oh-layout-page",
           "config":{"label":"Last","sidebar":true,"screenWidth":1280,"scale":0.5,"cards":["a",{"b":1}],"unset":null},
           "slots":{"default":[{"component":"oh-block","config":{"width":100},"slots":{"default":[]}}],"grid":[]}},
          {"uid":"second","component":"oh-map-page",
           "config":{"label":"Second","sidebar":true,"order":"20","icon":"f7:house","visibleTo":["role:administrator"]}},
          {"uid":"first","component":"oh-map-page","config":{"label":"First","sidebar":true,"order":"10"}},
          {"uid":"hidden","component":"oh-map-page","config":{"label":"Hidden","sidebar":false}},
          {"uid":"unset","component":"oh-map-page","config":{}}
        ]
        """)
        #expect(pages.map(\.uid) == ["first", "second", "last"])
        #expect(pages.map(\.label) == ["First", "Second", "Last"])
        #expect(pages.map(\.icon) == ["", "f7:house", ""])
        #expect(pages.map(\.visibleTo) == [[], ["role:administrator"], []])
        #expect(pages.map(\.order) == [10, 20, OpenHABUIPage.defaultOrder])
        #expect(pages.first?.url == "http://192.168.2.10:8080/page/first")
    }

    /// The code editor of Main UI saves `order: 50` as a number (issue 1413).
    @Test("Reads an order saved as a number, and does without one it cannot read")
    func order() async throws {
        let pages = try await pages(answering: """
        [
          {"uid":"number","config":{"sidebar":true,"order":50}},
          {"uid":"string","config":{"sidebar":true,"order":"5"}},
          {"uid":"text","config":{"sidebar":true,"order":"soon"}},
          {"uid":"list","config":{"sidebar":true,"order":[1]}}
        ]
        """)
        #expect(pages.prefix(2).map(\.uid) == ["string", "number"])
        #expect(pages.map(\.order) == [5, 50, OpenHABUIPage.defaultOrder, OpenHABUIPage.defaultOrder])
    }

    /// openHAB 5.2.4 sends an order saved as the number 20 as `20.0`.
    @Test("Reads an order sent as a decimal number")
    func decimalOrder() async throws {
        let pages = try await pages(answering: """
        [
          {"uid":"late","config":{"sidebar":true,"order":30.0}},
          {"uid":"decimal","config":{"sidebar":true,"order":20.0}},
          {"uid":"fraction","config":{"sidebar":true,"order":21.7}},
          {"uid":"text","config":{"sidebar":true,"order":"25.0"}},
          {"uid":"first","config":{"sidebar":true,"order":"10"}}
        ]
        """)
        #expect(pages.map(\.uid) == ["first", "decimal", "fraction", "text", "late"])
        #expect(pages.map(\.order) == [10, 20, 21, 25, 30])
    }

    @Test("Leaves out a page whose limit it cannot read, and only that one")
    func unreadableLimit() async throws {
        let pages = try await pages(answering: """
        [
          {"uid":"open","config":{"sidebar":true,"visibleTo":null}},
          {"uid":"text","config":{"sidebar":true,"visibleTo":"role:administrator"}},
          {"uid":"mixed","config":{"sidebar":true,"visibleTo":["role:user",1]}},
          {"uid":"nobody","config":{"sidebar":true,"visibleTo":[]}}
        ]
        """)
        #expect(Set(pages.map(\.uid)) == ["open", "nobody"])
    }

    @Test("Says that the server refused the sign-in")
    func unauthorized() async {
        await #expect {
            try await pages(answering: #"{"error":{"message":"Invalid credentials","http-code":401}}"#, status: .unauthorized)
        } throws: { error in
            guard case OpenAPIServiceError.unAuthorized = error else { return false }
            return true
        }
    }

    @Test("Any other answer than 200 is an error with its status")
    func otherStatus() async {
        await #expect {
            try await pages(answering: "[]", status: .notFound)
        } throws: { error in
            guard case let OpenAPIServiceError.undocumented(status, _) = error else { return false }
            return status == 404
        }
    }
}
