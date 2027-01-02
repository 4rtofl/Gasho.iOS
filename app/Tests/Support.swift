// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import Foundation
import XCTest

@testable import GashoCanary

/// ci/test-server.mjs on the Mac, which ci/sim-test.sh starts. The simulator reaches it by two host names.
enum Server {
    static let port = 18730
    /// Stands for the device's token: ci/sim-test.sh looks that nothing logged has it (ci/check-events.py, SECRET).
    static let cookie = "gasho_device=gasho-secret-device.token"

    static func url(_ path: String, host: String = "127.0.0.1", scheme: String = "http") -> URL {
        URL(string: "\(scheme)://\(host):\(port)\(path)")!
    }

    static func socket(_ path: String) -> URL {
        url(path, scheme: "ws")
    }

    /// The answer of `/redirect` that leads to `target`.
    static func redirect(to target: URL, status: Int = 302, host: String = "127.0.0.1") -> URL {
        var parts = URLComponents(url: url("/redirect", host: host), resolvingAgainstBaseURL: false)!
        // Encoded whole: `target` may be such a redirect itself.
        let encoded = target.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        parts.percentEncodedQuery = "status=\(status)&to=\(encoded)"
        return parts.url!
    }

    /// How many WebSockets are open at the server.
    static func openSockets() async throws -> Int {
        let (data, _) = try await URLSession.shared.data(from: url("/sockets"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Int])["open"] ?? -1
    }
}

/// What `/echo` got.
struct Echo: Decodable {
    let method: String
    let headers: [[String]]
    let body: String

    init(_ data: Data) throws {
        self = try JSONDecoder().decode(Echo.self, from: data)
    }

    func values(_ name: String) -> [String] {
        headers.filter { $0[0] == name }.map { $0[1] }
    }
}

/// What the shell logged of `event` since the tests began (EventLog), without `at` and `event`.
func logged(_ event: String) throws -> [[String: Any]] {
    let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let log = try String(contentsOf: documents.appendingPathComponent("events.jsonl"), encoding: .utf8)
    return try log.split(separator: "\n").compactMap { line in
        var fields = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        guard fields?.removeValue(forKey: "event") as? String == event else {
            return nil
        }
        fields?.removeValue(forKey: "at")
        return fields
    }
}

/// The lines in the files of `log` that are not compressed, the oldest file first (RunLog).
func runLogLines(_ log: RunLog) throws -> [[String: String]] {
    try FileManager.default.contentsOfDirectory(atPath: log.directory.path)
        .filter { $0.hasSuffix(".jsonl") }
        .sorted()
        .flatMap { name in
            try String(contentsOf: log.directory.appendingPathComponent(name), encoding: .utf8).split(separator: "\n")
        }
        .map { try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: String]) }
}

/// Waits until `condition` holds, and fails when it does not in time.
///
/// The time is for CI's Mac, on which the test server took 10 s for its first answer just after the simulator's start,
/// and WebKit 32 s to start a page's process (run 53118334058). It ends before the test's own time
/// (`-maximum-test-execution-time-allowance` in ci/sim-test.sh).
@MainActor
func eventually(
    _ what: String,
    within seconds: TimeInterval = 90,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: @MainActor () async throws -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if try await condition() {
            return
        }
        try await Task.sleep(for: .milliseconds(50))
    }
    XCTFail("not within \(seconds) s: \(what)", file: file, line: line)
}
