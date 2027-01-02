// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import XCTest

@testable import GashoCanary

/// What the app has in its bundle (web/dist, from ci/build-web.sh).
final class BundledPageTests: XCTestCase {
    private func text(_ path: String) throws -> String {
        try String(contentsOf: SchemeHandler.bundled.appendingPathComponent(path), encoding: .utf8)
    }

    func testThePageAndTheAppAreThere() throws {
        for name in ["index.html", "index.js", "host.mjs", "gasho-gpui.js", "gasho-gpui_bg.wasm"] {
            let file = SchemeHandler.bundled.appendingPathComponent(name)
            XCTAssertGreaterThan(try Data(contentsOf: file, options: .mappedIfSafe).count, 0, name)
        }
    }

    /// The event log can be taken off the iPhone with the Files app (CONTRIBUTING.md, 「起動の記録を取り出す」). That
    /// nothing else is in Documents: ci/check-events.py --documents.
    func testTheFilesAppShowsTheEventLog() {
        for key in ["UIFileSharingEnabled", "LSSupportsOpeningDocumentsInPlace"] {
            XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: key) as? Bool, true, key)
        }
    }

    // 4rtofl/Gasho.iOS#14, condition 7

    func testTheLicensesOfTheFontsAreThere() throws {
        for (file, holder, name) in [
            ("gen-interface-jp-OFL.txt", "Gen Interface JP", "SIL OPEN FONT LICENSE"),
            ("liberation-fonts-OFL.txt", "Liberation", "SIL OPEN FONT LICENSE"),
            ("noto-emoji-OFL.txt", "Google", "SIL OPEN FONT LICENSE"),
            ("dejavu-fonts-LICENSE.txt", "Tavmjong Bah", "Bitstream Vera Fonts Copyright"),
        ] {
            let license = try text("licenses/\(file)")
            XCTAssertTrue(license.localizedCaseInsensitiveContains(name), file)
            XCTAssertTrue(license.contains(holder), file)
        }
    }

    func testTheLicensesOfTheRestAreThere() throws {
        // The icons and the parts copied into Gasho.GPUI's source, and the Rust crates it is built with.
        let copied = try text("licenses/gasho-gpui.txt")
        XCTAssertTrue(copied.contains("Lucide Icons and Contributors"))
        XCTAssertTrue(copied.contains("Permission to use, copy, modify, and/or distribute this software"))
        // In each of the folders the app is built from (Gasho.GPUI's scripts/web.ts, LINKED).
        for file in ["assets/fonts/DejaVuSans.ttf", "crates/core/src/emoji.tsv", "vendor/oxml-layout/src/lib.rs"] {
            XCTAssertTrue(copied.contains("\n\(file)\n"), file)
        }
        // 4rtofl's own are not what others made, whichever year they are of.
        XCTAssertFalse(copied.contains("\ncrates/core/src/runlog.rs\n"))
        let crates = try text("licenses/rust-crates.txt")
        XCTAssertTrue(crates.contains("gpui 0."))
        XCTAssertTrue(crates.contains("Apache License"))
    }
}
