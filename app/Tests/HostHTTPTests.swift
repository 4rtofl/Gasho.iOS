// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import XCTest

@testable import GashoCanary

@MainActor
final class HostHTTPTests: XCTestCase {
    private let http = HostHTTP()

    private func send(_ request: HostHTTP.Request) async -> Result<HostHTTP.Response, HostFailure> {
        await withCheckedContinuation { continuation in
            http.send(request) { continuation.resume(returning: $0) }
        }
    }

    private func get(_ url: URL, cookie: String? = Server.cookie, follow: Bool = true) async throws -> HostHTTP.Response {
        var request = HostHTTP.Request(url: url, maxBytes: 1_000_000)
        // Long, here and wherever an answer is to come: on CI's Mac the first ones take many seconds.
        request.connectTimeout = 60
        request.headers = cookie.map { [(name: "cookie", value: $0)] } ?? []
        request.follow = follow
        return try await send(request).get()
    }

    private func echo(_ url: URL, cookie: String? = Server.cookie) async throws -> Echo {
        try Echo(await get(url, cookie: cookie).body)
    }

    /// The failure is told by its reason, not by how soon it comes: CI's Mac took 5 s for a refused connection (run
    /// 53118334058). `within` is only for a time limit of the request's own, and shorter than what would come without it.
    private func assertFails(
        _ request: HostHTTP.Request,
        _ reason: String,
        within seconds: TimeInterval? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let started = Date()
        switch await send(request) {
        case let .success(response):
            XCTFail("answered \(response.status)", file: file, line: line)
        case let .failure(failure):
            XCTAssertTrue(failure.message.hasPrefix(reason), failure.message, file: file, line: line)
        }
        if let seconds {
            XCTAssertLessThan(Date().timeIntervalSince(started), seconds, file: file, line: line)
        }
    }

    // 1

    func testSendsTheCookieGivenAndNoOrigin() async throws {
        let echo = try await self.echo(Server.url("/echo"))
        XCTAssertEqual(echo.method, "GET")
        XCTAssertEqual(echo.values("cookie"), [Server.cookie])
        XCTAssertEqual(echo.values("origin"), [])
    }

    func testSetCookieIsReadOneByOneAndNotSentBack() async throws {
        let response = try await get(Server.url("/set-cookie"), cookie: nil)
        XCTAssertEqual(response.headers.filter { $0.name == "set-cookie" }.map(\.value), [
            "gasho_device=gasho-secret-id.token; Path=/; HttpOnly; Expires=Wed, 21 Oct 2037 07:28:00 GMT",
            "other=1; Path=/",
        ])
        XCTAssertEqual(response.headers.first { $0.name == "x-two" }?.value, "a")

        let without = try await echo(Server.url("/echo"), cookie: nil)
        XCTAssertEqual(without.values("cookie"), [])
        let own = try await echo(Server.url("/echo"), cookie: "mine=1")
        XCTAssertEqual(own.values("cookie"), ["mine=1"])
    }

    func testSendsTheBodyAndHeadersOfThePagesMessage() async throws {
        let body = Data((0 ..< 3_000_000).map { UInt8(truncatingIfNeeded: $0) })
        let request = try XCTUnwrap(HostHTTP.Request([
            "method": "POST",
            "url": Server.url("/echo").absoluteString,
            "headers": [["content-type", "application/json"], ["cookie", "a=1"], ["cookie", "b=2"]],
            "body": body.base64EncodedString(),
            "redirects": "manual",
            "connectTimeoutMs": 60000,
            "timeoutMs": 90000,
            "maxBytes": 10_000_000,
        ]))
        XCTAssertFalse(request.follow)
        XCTAssertEqual(request.connectTimeout, 60)
        XCTAssertEqual(request.timeout, 90)
        let echo = try Echo(await send(request).get().body)
        XCTAssertEqual(echo.method, "POST")
        XCTAssertEqual(echo.values("content-type"), ["application/json"])
        XCTAssertEqual(echo.values("cookie"), ["a=1; b=2"])
        XCTAssertEqual(echo.body, body.base64EncodedString())
    }

    // 2

    func testManualGivesTheRedirectItself() async throws {
        for status in [301, 302, 303, 307, 308] {
            let url = Server.redirect(to: Server.url("/echo"), status: status)
            let response = try await get(url, follow: false)
            XCTAssertEqual(response.status, status)
            XCTAssertEqual(response.headers.first { $0.name == "location" }?.value, Server.url("/echo").absoluteString)
            XCTAssertEqual(String(data: response.body, encoding: .utf8), "elsewhere")
        }
    }

    func testFollowKeepsTheCookieOnTheSameHost() async throws {
        let response = try await get(Server.redirect(to: Server.url("/echo")))
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(try Echo(response.body).values("cookie"), [Server.cookie])
    }

    func testFollowLeavesTheCookieBehindOnceTheHostChanges() async throws {
        let there = Server.url("/echo", host: "localhost")
        let elsewhere = try await echo(Server.redirect(to: there))
        XCTAssertEqual(elsewhere.values("host"), ["localhost:\(Server.port)"])
        XCTAssertEqual(elsewhere.values("cookie"), [])

        // And back again: 127.0.0.1, localhost, 127.0.0.1.
        let back = Server.redirect(to: Server.redirect(to: Server.url("/echo"), host: "localhost"))
        let again = try await echo(back)
        XCTAssertEqual(again.values("host"), ["127.0.0.1:\(Server.port)"])
        XCTAssertEqual(again.values("cookie"), [])
    }

    /// The rule alone, as the test server has no https. That what is left behind once stays so is seen above.
    func testTheCookieIsLeftBehindFromHTTPSToHTTP() throws {
        func keeps(_ from: String, _ to: String) throws -> Bool {
            HostHTTP.keepsCredentials(from: URL(string: from), to: try XCTUnwrap(URL(string: to)))
        }
        XCTAssertFalse(try keeps("https://hub.example/a", "http://hub.example/a"))
        XCTAssertFalse(try keeps("HTTPS://hub.example/a", "HTTP://hub.example:8080/a"))
        XCTAssertTrue(try keeps("https://hub.example/a", "https://HUB.example/b"))
        XCTAssertTrue(try keeps("http://hub.example/a", "https://hub.example/a"))
        XCTAssertTrue(try keeps("http://hub.example/a", "http://hub.example:7742/b"))
        XCTAssertFalse(try keeps("https://hub.example/a", "https://other.example/a"))
    }

    func testFollowsTenRedirectsAndNoMore() async throws {
        let response = try await get(Server.url("/hops/10"))
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(try Echo(response.body).values("cookie"), [Server.cookie])
        await assertFails(HostHTTP.Request(url: Server.url("/hops/11"), connectTimeout: 60, maxBytes: 1000),
                          "リダイレクトが多すぎます")
    }

    // 3

    func testClientAndServerErrorsAreAnswers() async throws {
        for status in [400, 401, 404, 500, 503] {
            let response = try await get(Server.url("/status/\(status)"))
            XCTAssertEqual(response.status, status)
            XCTAssertEqual(String(data: response.body, encoding: .utf8), "answer \(status)")
        }
    }

    func testFailsWhenNoOneListens() async {
        // Refused, which is told at once: not when the time to connect is up, which has words of its own.
        let request = HostHTTP.Request(url: URL(string: "http://127.0.0.1:1/")!, connectTimeout: 60, maxBytes: 1000)
        await assertFails(request, "接続できません：")
    }

    func testFailsWhenTheHostDoesNotAnswerTheConnection() async {
        // TEST-NET-1: no one's address.
        let request = HostHTTP.Request(url: URL(string: "http://192.0.2.1/")!, connectTimeout: 1, maxBytes: 1000)
        // Sooner than the 10 s a request has when it says nothing.
        await assertFails(request, "時間内に接続できませんでした", within: 9)
    }

    func testAServerSlowToAnswerIsConnected() async throws {
        let request = HostHTTP.Request(url: Server.url("/slow?ms=3000"), connectTimeout: 1, timeout: 90, maxBytes: 1000)
        let response = try await send(request).get()
        XCTAssertEqual(String(data: response.body, encoding: .utf8), "late")
    }

    func testFailsWhenTheTimeIsUp() async {
        let timeIsUp = "時間内に答えが返りませんでした"
        await assertFails(HostHTTP.Request(url: Server.url("/slow?ms=20000"), timeout: 1, maxBytes: 1000), timeIsUp)
        // The headers and the start of the body are there; the time is for all of it.
        await assertFails(HostHTTP.Request(url: Server.url("/stall"), timeout: 1, maxBytes: 1000), timeIsUp)
    }

    func testFailsWhenTheBodyIsTooLarge() async throws {
        let bytes = { HostHTTP.Request(url: Server.url("/bytes/50000"), connectTimeout: 60, maxBytes: $0) }
        let response = try await send(bytes(50000)).get()
        XCTAssertEqual(response.body.count, 50000)
        await assertFails(bytes(49999), "応答が大きすぎます")
    }
}
