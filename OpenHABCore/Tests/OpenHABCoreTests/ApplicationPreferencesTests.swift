// Copyright (c) 2010-2027 Contributors to the openHAB project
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
@testable import OpenHABCore
import Testing

struct ApplicationPreferencesTests {
    @Test("Preferences saved before the setting existed do not limit the sitemap columns")
    func missingMaximumSitemapColumnsDecodesAsUnlimited() throws {
        let stored = Data(#"{"showSearchField": false, "sitemapDiagnosticsLogging": true}"#.utf8)

        let preferences = try JSONDecoder().decode(ApplicationPreferences.self, from: stored)

        #expect(preferences.maximumSitemapColumns == ApplicationPreferences.sitemapColumnsLimit)
        #expect(!preferences.showSearchField)
        #expect(preferences.sitemapDiagnosticsLogging)
    }

    @Test("The maximum sitemap columns survive encoding and decoding")
    func maximumSitemapColumnsRoundTrips() throws {
        let preferences = ApplicationPreferences(maximumSitemapColumns: 1)

        let decoded = try JSONDecoder().decode(ApplicationPreferences.self, from: JSONEncoder().encode(preferences))

        #expect(decoded == preferences)
        #expect(decoded.maximumSitemapColumns == 1)
    }
}
