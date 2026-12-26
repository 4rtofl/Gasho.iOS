// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import Security
import XCTest

@testable import GashoCanary

final class HostStoreTests: XCTestCase {
    private static let service = "org.Artofl.gasho.canary.tests.store"
    private let store = HostStore(service: HostStoreTests.service)

    override func setUp() {
        store.remove()
    }

    override func tearDown() {
        store.remove()
    }

    // 7. That it is there after the app ends and starts again: the last test here, and ci/sim-smoke.sh.

    func testNoneIsSavedAtFirst() throws {
        XCTAssertNil(try store.read())
    }

    func testTheLastOneSavedIsReadAsItWas() throws {
        for count in 1 ... 20 {
            try store.write(#"{"token":"gasho-secret-\#(count)"}"#)
        }
        let last = "{\n  \"token\": \"gasho-secret\",\n  \"名前\": \"\\u0041 😀\"\n}\n"
        try store.write(last)
        XCTAssertEqual(try HostStore(service: Self.service).read(), last)
        try store.write("")
        XCTAssertEqual(try store.read(), "")
    }

    func testItIsReadableAfterTheFirstUnlockOnThisDeviceOnly() throws {
        for json in ["added", "updated"] {
            try store.write(json)
            var result: CFTypeRef?
            let status = SecItemCopyMatching([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: Self.service,
                kSecReturnAttributes as String: true,
            ] as CFDictionary, &result)
            XCTAssertEqual(status, errSecSuccess)
            let attributes = try XCTUnwrap(result as? [String: Any])
            XCTAssertEqual(attributes[kSecAttrAccessible as String] as? String,
                           kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        }
    }

    /// Leaves settings where the app itself keeps them, for ci/sim-smoke.sh: started after the tests, the app finds them
    /// (`host-start` in the event log). They are as the sample's screen left them on the phones that had it, which the
    /// app is to take for none registered.
    func testTheSettingsStayForTheAppsNextLaunch() throws {
        let app = HostStore()
        try app.write(#"{"server":"","sample":{"value":"見本","launches":3,"token":"gasho-secret-sample"}}"#)
        XCTAssertNotNil(try app.read())
    }
}
