// SPDX-FileCopyrightText: 2027 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import UIKit
import WebKit
import XCTest

@testable import GashoCanary

/// What Gasho.GPUI's own app, the wasm module the app bundles, leaves in the run log (4rtofl/Gasho.iOS#50): from its
/// Rust through the page to a file.
///
/// The page is the bundled one. Before it starts the app, a script of the test's changes what WebKit gives it, as the
/// simulator cannot draw (CONTRIBUTING.md, 「シミュレーターで描けないとき」); nothing of the app is made for the tests.
@MainActor
final class AppLogTests: XCTestCase {
    /// Within one day in UTC: on the next, the file before is compressed, and `runLogLines` reads it no more.
    private static let now = Date(timeIntervalSince1970: 1_798_848_000)
    /// WebGL it is, also where WebKit has WebGPU.
    private static let webGL = "Object.defineProperty(Navigator.prototype, 'gpu', { value: undefined });"
    /// Each draw with a shader crashes the simulator's WebKit: none is made.
    private static let noDraws = """
        for (const name of ["drawArrays", "drawElements", "drawRangeElements", "drawArraysInstanced",
                            "drawElementsInstanced", "blitFramebuffer"]) {
          WebGL2RenderingContext.prototype[name] = () => {};
        }
        """
    /// What WebGL does once its context is lost. The app's renderer panics on it.
    private static let noPrograms = "WebGL2RenderingContext.prototype.createProgram = () => null;"

    private let store = HostStore(service: "org.Artofl.gasho.canary.tests.app")
    /// The device's, another for each test: the test server refuses a device it has opened a WebSocket for.
    private var token = ""
    private var root = URL(fileURLWithPath: "/")
    private var log = RunLog.shared
    private var host: Host?
    private var page: Page?
    private var window: UIWindow?

    override func setUp() async throws {
        store.remove()
        token = "gasho-secret-\(UUID().uuidString)"
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        log = RunLog(directory: root.appendingPathComponent("logs"), now: { Self.now })
    }

    override func tearDown() async throws {
        page?.webView.removeFromSuperview()
        page = nil
        host?.sockets.closeAll()
        host = nil
        window = nil
        store.remove()
        log = RunLog.shared
        try? FileManager.default.removeItem(at: root)
    }

    /// Opens the bundled page, which runs `script` before its own.
    private func open(_ script: String) async throws {
        let web = root.appendingPathComponent("web")
        try FileManager.default.copyItem(at: SchemeHandler.bundled, to: web)
        let index = web.appendingPathComponent("index.html")
        let html = try String(contentsOf: index, encoding: .utf8)
        let own = #"<script type="module""#
        XCTAssertEqual(html.components(separatedBy: own).count, 2, "one script")
        try Data(html.replacingOccurrences(of: own, with: "<script>\(script)</script>\(own)").utf8)
            .write(to: index, options: .atomic)

        let notifications = HostNotifications()
        // No question to the person, which would stay on the simulator's screen.
        notifications.system = HostNotifications.System(ask: { false }, add: { _ in }, setBadge: { _ in })
        let host = Host(store: store, notifications: notifications, sockets: HostSockets(), log: log)
        self.host = host
        let page = Page(root: web, host: host)
        self.page = page
        try await eventually("a scene") { self.scene != nil }
        let window = UIWindow(windowScene: try XCTUnwrap(scene))
        window.rootViewController = UIViewController()
        page.webView.frame = window.bounds
        window.rootViewController?.view.addSubview(page.webView)
        window.makeKeyAndVisible()
        self.window = window
    }

    private var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    private func lines(from part: String) throws -> [[String: String]] {
        try runLogLines(log).filter { $0["from"] == part }
    }

    /// Waits for what the app says: its first shaders alone take up to 15 s and more on CI's Macs. When it does not come,
    /// the failure has the lines that did.
    private func wait(_ what: String, _ condition: @MainActor () throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(200)
        while try !condition() {
            guard Date() < deadline else {
                let lines = try runLogLines(log)
                XCTFail("not within 200 s: \(what). The log: \(lines)")
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    // 完了の条件 1

    /// The stand-in for gasho-hub (ci/test-server.mjs) closes the app's first WebSocket, and refuses the next ones.
    func testTheAppsStartAndWhyItIsNotConnectedAreInTheRunLog() async throws {
        let server = Server.url("").absoluteString
        try store.write(#"{"server":"\#(server)","deviceId":"phone","token":"\#(token)","name":"iPhone"}"#)
        try await open(Self.webGL + Self.noDraws)

        let refused = "disconnected: not opened: HTTP 503"
        try await wait("the refusal") { try self.lines(from: "hub").contains { $0["text"] == refused } }
        let starts = try lines(from: "start")
        XCTAssertEqual(starts.map { $0["level"] }, ["info"])
        let start = try XCTUnwrap(starts.first?["text"])
        XCTAssertNotNil(start.wholeMatch(of: #/gasho-gpui-canary \d+\.\d+\.\d+ started \(web\)/#), start)
        let hub = try lines(from: "hub")
        XCTAssertEqual(hub.map { $0["text"] }, ["connected", "disconnected: closed (4000)", refused])
        XCTAssertEqual(hub.map { $0["level"] }, ["info", "warn", "warn"])
        XCTAssertFalse(try runLogLines(log).description.contains(token))
    }

    // 完了の条件 2

    func testAPanicOfTheAppIsInTheRunLogWithItsReason() async throws {
        try await open(Self.webGL + Self.noPrograms)

        try await wait("the panic, and that the app stopped") {
            try !self.lines(from: "panic").isEmpty && !self.lines(from: "shell").isEmpty
        }
        // What is left of the app may panic again after it.
        let panic = try XCTUnwrap(lines(from: "panic").first)
        XCTAssertEqual(panic["level"], "error")
        let text = try XCTUnwrap(panic["text"])
        XCTAssertNotNil(text.firstMatch(of: #/^panicked at \S+\.rs:\d+:\d+: /#), text)
        XCTAssertTrue(text.contains("Unable to create program object"), text)
    }
}
