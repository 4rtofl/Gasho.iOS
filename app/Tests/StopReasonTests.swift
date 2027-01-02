// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import XCTest

@testable import GashoCanary

/// What the event log gets of the message the app stopped with.
final class StopReasonTests: XCTestCase {
    private func text(_ message: String) -> String {
        let fields = StopReason.loggable(message)
        XCTAssertTrue(Set(fields.keys).isSubset(of: ["place", "reason"]), "\(fields.keys)")
        return fields.values.joined(separator: " | ")
    }

    func testAPanicHasItsPlaceAndItsWords() {
        // As in run 53147305884.
        XCTAssertEqual(StopReason.loggable("""
            アプリが止まりました: panicked at /home/runner/.cargo/registry/src/index.crates.io-1949cf8c6b5b557f/\
            wgpu-hal-31.0.1/src/gles/device.rs:833:54:
            called `Result::unwrap()` on an `Err` value: "Unable to create program object"
            """), [
            "place": "wgpu-hal-31.0.1/src/gles/device.rs:833:54",
            "reason": "called Result::unwrap on an Err value Unable to create program object",
        ])
        XCTAssertEqual(StopReason.loggable("""
            アプリが止まりました: panicked at src/main.rs:5:7:
            index out of bounds: the len is 3 but the index is 7
            """), [
            "place": "src/main.rs:5:7",
            "reason": "index out of bounds the len is 3 but the index is 7",
        ])
    }

    func testAnErrorOfTheScriptsHasItsWords() {
        XCTAssertEqual(StopReason.loggable("アプリを読み込めません：TypeError: Importing a module script failed."),
                       ["reason": "… Importing a module script failed"])
        XCTAssertEqual(StopReason.loggable(""), ["reason": ""])
    }

    func testTokensCookiesAndURLsAreLeftOut() {
        for message in [
            "panicked at src/a.rs:1:1:\nbad answer from https://hub.example/ws?token=sesame for hub.example:7742",
            "panicked at src/a.rs:1:1:\nheader Cookie: gasho_device=sesame; other=sesame",
            "panicked at src/a.rs:1:1:\ncookie sesame was refused",
            "panicked at src/a.rs:1:1:\nAuthorization: Bearer sesame",
            "panicked at src/a.rs:1:1:\nthe device's token is sesame",
            #"panicked at src/a.rs:1:1: called `Result::unwrap()` on an `Err` value: Error("unknown field sesame", line: 1)"#,
            #"panicked at src/a.rs:1:1: called `Result::unwrap()` on an `Err` value: "invalid type: string \"sesame\"""#,
            "panicked at src/a.rs:1:1:\nno device gasho-sesame-id.c2VzYW1l",
            "panicked at src/a.rs:1:1:\nno device abcdefghijklmnopqrstuvwxyzsesame",
            "panicked at https://sesame/a.rs:1:1:\nwhat",
        ] {
            let logged = text(message)
            XCTAssertFalse(logged.contains("sesame"), logged)
            XCTAssertFalse(logged.contains("hub"), logged)
        }
    }

    func testWhatPeopleWroteIsLeftOut() {
        let inside = text("""
            panicked at src/a.rs:1:1:
            byte index 1 is not a char boundary; it is inside 'あ' (bytes 0..3) of `あの話 dinner at eight`
            """)
        XCTAssertFalse(inside.contains("dinner"), inside)
        XCTAssertFalse(inside.contains("あ"), inside)
        XCTAssertTrue(inside.contains("is not a char boundary"), inside)

        // Cut at whichever comes first, also when what is quoted has the other.
        for quoted in ["dinner at eight", "dinner of `eight` at home"] {
            let slicing = text("panicked at src/a.rs:1:1:\nbegin <= end (4 <= 2) when slicing `\(quoted)`")
            for word in ["dinner", "eight", "home"] {
                XCTAssertFalse(slicing.contains(word), slicing)
            }
            XCTAssertTrue(slicing.contains("begin … end"), slicing)
        }
        let of = text("panicked at src/a.rs:1:1:\nbyte index 9 is out of bounds of `dinner when slicing `eight``")
        XCTAssertFalse(of.contains("dinner"), of)
        XCTAssertTrue(of.contains("is out of bounds"), of)
    }

    func testAMessageWithoutEndIsCut() {
        XCTAssertLessThan(text(String(repeating: "word ", count: 100_000)).count, 400)
    }
}
