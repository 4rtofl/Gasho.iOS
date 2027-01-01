// SPDX-FileCopyrightText: 2027 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import XCTest

@testable import GashoCanary

/// What the run log hides (Redactor). The examples in Resources/redact.json are gasho-log's (Gasho.Daemon), at the
/// commit in Resources/redact.rev: ci/redact-copy.sh looks that they are the same.
final class RedactorTests: XCTestCase {
    private struct Example: Decodable {
        let name: String
        let secrets: [String]
        let text: String
        let out: String

        enum CodingKeys: String, CodingKey {
            case name, secrets, out
            case text = "in"
        }
    }

    private func hidden(_ text: String, secrets: [String] = [], line: UInt = #line) -> String {
        let redactor = Redactor()
        secrets.forEach(redactor.add)
        let once = redactor.redact(text)
        XCTAssertEqual(redactor.redact(once), once, "hidden twice", line: line)
        return once
    }

    // 4rtofl/Gasho.iOS#46, condition 5

    func testEverySharedExampleGivesWhatItSays() throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "redact", withExtension: "json"))
        let examples = try JSONDecoder().decode([Example].self, from: Data(contentsOf: file))
        XCTAssertEqual(examples.count, 72)
        for example in examples {
            XCTAssertEqual(hidden(example.text, secrets: example.secrets), example.out, example.name)
        }
    }

    /// Made here, not kept in a file: what looks like a real key would have GitHub's scan of secrets tell of it.
    func testAKeyIsToldByItsBeginning() {
        let keys = [
            "ghp_" + String(repeating: "a1B2", count: 9),
            "github_pat_" + String(repeating: "a1B2_", count: 8),
            "xoxb-" + "123-456-abc",
            "AKIA" + "ABCDEFGH23456789",
            "AIza" + String(repeating: "aB3-_", count: 7),
            "ya29." + "a0Af-b_c.d",
            "sk-proj-" + String(repeating: "x", count: 20),
        ]
        for key in keys {
            XCTAssertEqual(hidden("key \(key) rejected"), "key … rejected")
            XCTAssertEqual(hidden("/tmp/\(key)/x"), "/tmp/…/x")
        }
        for word in ["sk-learn", "ghp_", "AKIA", "ya29", "task-0123456789-0123456789", "xoxo"] {
            XCTAssertEqual(hidden(word), word)
        }
    }

    func testASecretWithinAnotherDoesNotLeaveTheRestOfIt() {
        let secrets = ["secret-one", "secret-one-and-two"]
        XCTAssertEqual(hidden("secret-one-and-two, secret-one", secrets: secrets), "…, …")
    }

    func testAnAddressOfIPv6KeepsItsHost() {
        XCTAssertEqual(hidden("http://me:pw@[::1]:7742/ws?token=x (again)"), "http://…@[::1]:7742/ws?… (again)")
        XCTAssertEqual(hidden("[http://[fe80::1]/a]"), "[http://[fe80::1]/a]")
    }

    /// A line often goes on right after a URL: "not handed over to http://host:7740: why".
    func testAPortKeepsItsHostWhateverMarkIsAfterIt() {
        for url in ["http://host:7740", "ws://127.0.0.1:1", "https://[::1]:7740"] {
            for mark in ["", ":", ",", ".", ";", ")", "]", "}", "'", ").", "}',", ")]:"] {
                for after in ["", " refused", "/a", "ws://b:2", ",ws://b:2/c"] {
                    let text = "to \(url)\(mark)\(after)"
                    XCTAssertEqual(hidden(text), text)
                }
            }
        }
        // None of these is a port.
        for (text, out) in [
            ("http://u:12:x", "http://…"),
            ("http://u:12)x: refused", "http://… refused"),
            ("http://u:: refused", "http://… refused"),
            ("http://u:/a", "http://…/a"),
        ] {
            XCTAssertEqual(hidden(text), out)
        }
    }

    /// What cannot be told from a URL without a password.
    func testOfAPasswordWithASlashThisIsLeft() {
        for (text, out) in [
            ("https://u:p@q/ss@host/x", "https://…@q/ss@host/x"),
            ("https://u:12/ss@host/x", "https://u:12/ss@host/x"),
            ("https://u:12)/ss@host/x", "https://u:12)/ss@host/x"),
            ("https://u:pa/ss?x@host/y", "https://…/ss?…"),
        ] {
            XCTAssertEqual(hidden(text), out)
        }
    }

    /// What one of them hides is not passed over by the next: it may be the name of another key, whose value follows.
    func testASecretIsHiddenWhateverKeysAndSchemesAreBeforeIt() {
        let mark = "MARKprivate"
        let keys = ["Bearer ", "bearer  ", "Basic ", "token: ", "token=", "Cookie: ", "Authorization: ", "api_key => "]
        let quoted = ["Bearer \"", "password=\"", "secret='", "{\"secret\":\"", "{\\\"token\\\":\\\"", "\"passwd\" :\n\""]
        let redactor = Redactor()
        var wrong: [String] = []
        for first in keys + ["", "bad ", "(", "x; "] {
            for second in keys + ["", "bad ", "("] {
                for third in keys + quoted {
                    for after in ["", " and more", "\"", "'", ", x", "\"}", "\nnext"] {
                        let text = first + second + third + mark + after
                        let once = redactor.redact(text)
                        if once.contains(mark) || redactor.redact(once) != once {
                            wrong.append("\(text): \(once)")
                        }
                    }
                }
            }
        }
        XCTAssertEqual(wrong.count, 0, wrong.prefix(20).joined(separator: "\n"))
    }

    func testASecretThatWasToldIsHiddenWithItsPercentCodesInAnyCaseAndNoOtherLetter() {
        for (text, out) in [
            ("x%C3%A9%40b%2Fc-toldx", "x…x"),
            ("x%c3%A9%40b%2fc-toldx", "x…x"),
            ("x%c3%a9%40b%2fc-toldx", "x…x"),
            ("%c3%a9%40B%2fc-told", "%c3%a9%40B%2fc-told"),
            ("%c3%a9%40b%2fc-Told", "%c3%a9%40b%2fc-Told"),
            // What is before it is no part of a code of its own.
            ("%ab12-told", "%…"),
        ] {
            XCTAssertEqual(hidden(text, secrets: ["é@b/c-told", "ab12-told"]), out)
        }
    }

    /// Wherever a secret is in the user, the query or the fragment of a URL, and whatever is around the URL.
    func testASecretOfAURLIsHiddenWhereverItIs() {
        let mark = "MARKprivate"
        let around = ["", " ", "(", "](", "'", "@", ":1/", "?q", "あ", ",ws://u:p@b/", "https://a?b="]
        var urls: [String] = []
        for before in ["u:", "u:x/", "u:(", "u:[x]", "u:'", "u:%40", "u:あ", "u:12:", "u:12)."] {
            // What is between a "/" and a "?" is not told from a path.
            for after in ["", ":", "x/y", "@", ")", "?x", "あ"] where !(before.contains("/") && after.contains("?")) {
                urls.append("http://\(before)\(mark)\(after)@host")
            }
        }
        for before in ["?", "#", "?a=b&c=", "/x?next=https://", "/x?a@b/", "#("] {
            for after in ["", "/", "@x", "?", ")"] {
                urls.append("wss://host\(before)\(mark)\(after)")
            }
        }
        let redactor = Redactor()
        var wrong: [String] = []
        for url in urls {
            for before in around {
                for after in around {
                    let text = before + url + after
                    let once = redactor.redact(text)
                    if once.contains(mark) || redactor.redact(once) != once {
                        wrong.append("\(text): \(once)")
                    }
                }
            }
        }
        XCTAssertEqual(wrong.count, 0, wrong.prefix(20).joined(separator: "\n"))
    }

    /// What hides a part must not open another to what hides the rest, whichever is found first.
    func testWhatIsHiddenTwiceIsTheSameWhateverIsSideBySide() {
        let parts = ["password=", "Cookie: ", "\"token\":", "Bearer ", "https://u:", "pw@h/a", "?q=1", "told-one", "one two",
                     "\"", "'", "\\\"", " x ", "\n", ";", "…"]
        let redactor = Redactor()
        ["told-one", "one two", "password"].forEach(redactor.add)
        var wrong: [String] = []
        for first in parts {
            for second in parts {
                for third in parts {
                    for fourth in ["told-one", "\"", " x ", "\n"] {
                        let once = redactor.redact(first + second + third + fourth)
                        let twice = redactor.redact(once)
                        if twice != once {
                            wrong.append("\(first + second + third + fourth): \(once), then \(twice)")
                        }
                    }
                }
            }
        }
        XCTAssertEqual(wrong.count, 0, wrong.prefix(20).joined(separator: "\n"))
    }

    /// A line is hidden before it is cut, so a long one must take no longer than its length has it take.
    func testALongLineOfWhatLooksLikeSecretsIsDoneSoon() {
        let redactor = Redactor()
        for number in 0..<1000 {
            redactor.add("told-secret-\(number)")
        }
        for part in ["Bearer.", "Bearer \"", "'cookie: a", "password=\"", "token:", "token: ",
                     "token=\\'", "cookie: ", "Bearer token: ", "http://", "http://a?", "https://a@",
                     "\\\"token\\\":", "told-secret-", "eyJa.", "ya29."] {
            let text = String(repeating: part, count: 100_000 / part.utf8.count)
            let started = Date()
            _ = redactor.redact(text)
            XCTAssertLessThan(Date().timeIntervalSince(started), 5, part)
        }
    }
}
