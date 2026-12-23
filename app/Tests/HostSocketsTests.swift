// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import UIKit
import XCTest

@testable import GashoCanary

@MainActor
final class HostSocketsTests: XCTestCase {
    private var sockets = HostSockets(backgroundGrace: 0.3)
    private var events: [Int: [HostSockets.Event]] = [:]

    override func setUp() async throws {
        sockets = HostSockets(backgroundGrace: 0.3)
        events = [:]
        sockets.emit = { [weak self] id, event in
            self?.events[id, default: []].append(event)
        }
        try await eventually("no WebSocket left of another test") { try await Server.openSockets() == 0 }
    }

    override func tearDown() async throws {
        sockets.closeAll()
    }

    private func open(_ id: Int, _ path: String, connectTimeout: TimeInterval = 5) {
        sockets.open(id, url: Server.socket(path), headers: [(name: "cookie", value: Server.cookie)],
                     connectTimeout: connectTimeout)
    }

    /// Opens `/ws/echo`, and gives the headers of its handshake.
    private func openEcho(_ id: Int) async throws -> [[String]] {
        open(id, "/ws/echo")
        try await eventually("open, and the first text") { self.events[id]?.count == 2 }
        XCTAssertEqual(events[id]?.first, .open)
        guard case let .text(text) = events[id]?.last else {
            XCTFail("no text")
            return []
        }
        return try JSONDecoder().decode([[String]].self, from: Data(text.utf8))
    }

    private func post(_ name: Notification.Name) {
        NotificationCenter.default.post(name: name, object: UIApplication.shared)
    }

    // 4

    func testTheHandshakeHasTheCookieGivenAndNoOrigin() async throws {
        let headers = try await openEcho(1)
        XCTAssertEqual(headers.filter { $0[0] == "cookie" }.map { $0[1] }, [Server.cookie])
        XCTAssertEqual(headers.filter { $0[0] == "origin" }.map { $0[1] }, [])
    }

    func testATextOfSomeMegabytesGoesAndComes() async throws {
        _ = try await openEcho(1)
        let text = String(repeating: "会話の履歴です。", count: 150_000)
        XCTAssertGreaterThan(text.utf8.count, 3 * 1024 * 1024)
        sockets.send(1, text)
        try await eventually("the text back", within: 30) { self.events[1]?.count == 3 }
        XCTAssertTrue(events[1]?.last == .text(text))
    }

    // 5

    func testTheCloseCodeAndReasonOfTheServer() async throws {
        open(1, "/ws/close/4401")
        try await eventually("closed") { self.events[1]?.count == 2 }
        XCTAssertEqual(events[1], [.open, .close(code: 4401, reason: "test")])
    }

    func testTheTextsBeforeACloseComeFirst() async throws {
        open(1, "/ws/burst")
        try await eventually("closed") { self.events[1]?.count == 5 }
        XCTAssertEqual(events[1], [.open, .text("one"), .text("two"), .text("three"), .close(code: 4000, reason: "burst")])
    }

    func testARefusedHandshakeHasItsStatus() async throws {
        for (id, status) in [401, 403, 502].enumerated() {
            open(id, "/ws/deny/\(status)")
            try await eventually("failed") { self.events[id] != nil }
            guard events[id]?.count == 1, case let .failed(got, _) = events[id]?.first else {
                XCTFail("\(String(describing: events[id]))")
                continue
            }
            XCTAssertEqual(got, status)
        }
    }

    func testNoServerAndNoAnswerFailWithoutAStatus() async throws {
        sockets.open(1, url: URL(string: "ws://127.0.0.1:1/")!, headers: [], connectTimeout: 5)
        open(2, "/ws/never", connectTimeout: 1)
        try await eventually("both failed", within: 5) { self.events.count == 2 }
        for id in [1, 2] {
            guard events[id]?.count == 1, case .failed(status: nil, message: _) = events[id]?.first else {
                XCTFail("\(String(describing: events[id]))")
                continue
            }
        }
    }

    func testACutConnectionIs1006Once() async throws {
        open(1, "/ws/drop")
        try await eventually("cut") { self.events[1]?.count == 2 }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(events[1], [.open, .close(code: 1006, reason: "")])
    }

    func testNothingIsHeardAfterThePageCloses() async throws {
        _ = try await openEcho(1)
        sockets.send(1, "last")
        sockets.close(1)
        try await eventually("closed at the server") { try await Server.openSockets() == 0 }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(events[1]?.count, 2)
    }

    // 6

    func testTheBackgroundClosesItAndTheForegroundTellsOnce() async throws {
        _ = try await openEcho(1)
        post(UIApplication.didEnterBackgroundNotification)
        try await eventually("closed at the server") { try await Server.openSockets() == 0 }
        XCTAssertEqual(events[1]?.count, 2, "the page hears nothing in the background")

        // One asked for meanwhile does not open.
        open(2, "/ws/echo")
        try await Task.sleep(for: .seconds(1))
        XCTAssertNil(events[2])

        post(UIApplication.willEnterForegroundNotification)
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(events[1]?.dropFirst(2), [.close(code: 1006, reason: "")])
        guard events[2]?.count == 1, case .failed(status: nil, message: _) = events[2]?.first else {
            return XCTFail("\(String(describing: events[2]))")
        }

        // And it opens again.
        _ = try await openEcho(3)
    }

    func testAMomentInTheBackgroundLeavesItOpen() async throws {
        _ = try await openEcho(1)
        post(UIApplication.didEnterBackgroundNotification)
        // The page may still say that it is out of sight.
        sockets.send(1, "hidden")
        post(UIApplication.willEnterForegroundNotification)
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(events[1]?.dropFirst(2), [.text("hidden")])
    }
}
