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

import OpenHABCore
import Testing

struct OpenHABVersionTests {
    @Test("Reads major and minor", arguments: [
        ("5.2.4", 5, 2), ("5.3.0-SNAPSHOT", 5, 3), ("5.2.0.M1", 5, 2), ("4.10.1", 4, 10), ("5", 5, 0), (" 3.4.5\n", 3, 4)
    ])
    func parses(string: String, major: Int, minor: Int) {
        #expect(OpenHABVersion(string) == OpenHABVersion(major: major, minor: minor))
    }

    @Test("Reads nothing from what is no version", arguments: ["", "unknown", "v5.2"])
    func rejects(string: String) {
        #expect(OpenHABVersion(string) == nil)
    }

    @Test("Compares numbers, not text")
    func compares() {
        let versions = ["5.2.0", "3.4.0", "5.10.0", "4.3.0"].compactMap { OpenHABVersion($0) }
        #expect(versions.sorted().map { "\($0.major).\($0.minor)" } == ["3.4", "4.3", "5.2", "5.10"])
    }
}
