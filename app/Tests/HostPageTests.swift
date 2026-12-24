// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import UIKit
import WebKit
import XCTest

@testable import GashoCanary

/// The page's side (web/host.mjs) and Swift's together, in the app's own web view: a small page of gasho://app that
/// connects, and does what the tests ask.
@MainActor
final class HostPageTests: XCTestCase {
    private static let service = "org.Artofl.gasho.canary.tests.page"
    private static let html = """
    <!doctype html>
    <meta charset="utf-8">
    <script type="module">
      import { connectHost } from "./host.mjs";
      const nativeClipboard = navigator.clipboard;
      const within = (promise) => Promise.race([
        promise.then(() => "ok", (error) => `${error.name}: ${error.message}`),
        new Promise((resolve) => setTimeout(resolve, 3000, "no answer in 3 s")),
      ]);
      // WebKit's own clipboard.
      globalThis.facts = async () => ({
        write: nativeClipboard ? await within(nativeClipboard.writeText("facts")) : "none",
        read: nativeClipboard ? await within(nativeClipboard.read()) : "none",
      });
      globalThis.gashoHost = await connectHost();
      globalThis.connected = true;
    </script>
    """

    private let store = HostStore(service: HostPageTests.service)
    private var notifications = HostNotifications()
    private var window: UIWindow?
    private var page: Page?
    private var root = URL(fileURLWithPath: "/")
    private var outside: [URL] = []

    override func setUp() async throws {
        store.remove()
        notifications = HostNotifications()
        outside = []
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: SchemeHandler.bundled.appendingPathComponent("host.mjs"),
                                         to: root.appendingPathComponent("host.mjs"))
        try Data(Self.html.utf8).write(to: root.appendingPathComponent("index.html"))
        try await openPage()
    }

    override func tearDown() async throws {
        page?.webView.removeFromSuperview()
        page = nil
        window = nil
        store.remove()
        try? FileManager.default.removeItem(at: root)
    }

    /// A page of its own, as when the app starts.
    private func openPage() async throws {
        page?.webView.removeFromSuperview()
        let page = Page(root: root, host: Host(store: store, notifications: notifications))
        page.openOutside = { [weak self] in self?.outside.append($0) }
        self.page = page
        try await eventually("a scene") { self.scene != nil }
        let window = UIWindow(windowScene: try XCTUnwrap(scene))
        window.rootViewController = UIViewController()
        page.webView.frame = window.bounds
        window.rootViewController?.view.addSubview(page.webView)
        window.makeKeyAndVisible()
        self.window = window
        try await connected()
    }

    private var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    private func connected() async throws {
        try await eventually("connected", within: 30) {
            (try? await self.js("return globalThis.connected === true")) as? Bool == true
        }
    }

    /// Runs `body`, an async function's, in the page; it must return something.
    @discardableResult
    private func js(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        try await XCTUnwrap(page).webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: .page)
    }

    // 1, 3, 4, 5, through the page

    func testThePageSendsHTTPWithItsCookie() async throws {
        let answer = try await js("""
            const response = await gashoHost.http({
              method: "POST", url, headers: [["cookie", cookie]], body: new TextEncoder().encode("本文"),
              redirects: "manual", connectTimeoutMs: 5000, timeoutMs: 15000, maxBytes: 100000,
            });
            return { status: response.status, body: new TextDecoder().decode(response.body) };
            """, ["url": Server.url("/echo").absoluteString, "cookie": Server.cookie]) as? [String: Any]
        XCTAssertEqual(answer?["status"] as? Int, 200)
        let echo = try Echo(Data(XCTUnwrap(answer?["body"] as? String).utf8))
        XCTAssertEqual(echo.values("cookie"), [Server.cookie])
        XCTAssertEqual(echo.values("origin"), [])
        XCTAssertEqual(echo.body, Data("本文".utf8).base64EncodedString())
    }

    func testAnHTTPRequestThatFailsRejectsInThePage() async throws {
        let reason = try await js("""
            try {
              await gashoHost.http({ method: "GET", url: "http://127.0.0.1:1/", headers: [], body: null,
                redirects: "follow", connectTimeoutMs: 5000, timeoutMs: 5000, maxBytes: 100 });
              return "answered";
            } catch (error) {
              return error.message;
            }
            """) as? String
        XCTAssertTrue(try XCTUnwrap(reason).contains("接続できません"), reason ?? "")
    }

    func testThePagesWebSocket() async throws {
        let heard = try await js("""
            const heard = [];
            const text = "あ".repeat(1000000);
            await new Promise((resolve) => {
              const socket = gashoHost.webSocket({ url, headers: [["cookie", cookie]], connectTimeoutMs: 5000 }, (event) => {
                heard.push(event.type);
                if (heard.length === 2) {
                  heard.push(JSON.parse(event.data).filter(([name]) => name === "cookie").map(([, value]) => value)[0]);
                  socket.send(text);
                } else if (heard.length > 3) {
                  heard.push(event.data === text);
                  socket.close();
                  resolve();
                }
              });
            });
            const closed = await new Promise((resolve) => {
              gashoHost.webSocket({ url: closing, headers: [], connectTimeoutMs: 5000 }, (event) => {
                if (event.type !== "open") resolve(event);
              });
            });
            const failed = await new Promise((resolve) => {
              gashoHost.webSocket({ url: denying, headers: [], connectTimeoutMs: 5000 }, resolve);
            });
            return { heard: heard.map(String), closed: closed.code, failed: failed.status };
            """, [
            "url": Server.socket("/ws/echo").absoluteString,
            "closing": Server.socket("/ws/close/4401").absoluteString,
            "denying": Server.socket("/ws/deny/401").absoluteString,
            "cookie": Server.cookie,
        ]) as? [String: Any]
        XCTAssertEqual(heard?["heard"] as? [String], ["open", "text", Server.cookie, "text", "true"])
        XCTAssertEqual(heard?["closed"] as? Int, 4401)
        XCTAssertEqual(heard?["failed"] as? Int, 401)
    }

    // 7

    func testSettingsComeBackToAPageLoadedAgainAndToANewOne() async throws {
        let first = try await js("return gashoHost.config() === null")
        XCTAssertEqual(first as? Bool, true)
        let last = #"{"token":"gasho-secret-50","名前":"\n😀"}"#
        try await js("""
            const saves = [];
            for (let count = 0; count < 50; count += 1) {
              saves.push(gashoHost.saveConfig(`{"token":"gasho-secret-${count}"}`));
            }
            saves.push(gashoHost.saveConfig(last));
            await Promise.all(saves);
            return true;
            """, ["last": last])
        XCTAssertEqual(try store.read(), last)

        try await js("globalThis.connected = false; setTimeout(() => location.reload()); return true;")
        try await connected()
        var config = try await js("return gashoHost.config()")
        XCTAssertEqual(config as? String, last)

        try await openPage()
        config = try await js("return gashoHost.config()")
        XCTAssertEqual(config as? String, last)
        let name = try await js("return gashoHost.deviceName")
        XCTAssertEqual(name as? String, UIDevice.current.name)
    }

    /// WebKit ended the page's process, as it does for one that takes too much memory: the page is loaded again.
    func testThePageIsLoadedAgainOnceItsProcessEnded() async throws {
        let page = try XCTUnwrap(page)
        try await js("globalThis.before = true; return true;")
        page.webViewWebContentProcessDidTerminate(page.webView)
        try await eventually("a new page", within: 30) {
            (try? await self.js("return connected === true && globalThis.before === undefined")) as? Bool == true
        }
    }

    // 9

    func testAPressedNotificationComesOnceAlsoFromBeforeThePageListened() async throws {
        notifications.pressed("before")
        try await js("""
            globalThis.pressed = [];
            gashoHost.onNotificationOpened((id) => pressed.push(id));
            return true;
            """)
        try await eventually("the one before") { try await self.js("return pressed") as? [String] == ["before"] }
        notifications.pressed("after")
        try await eventually("the next") { try await self.js("return pressed") as? [String] == ["before", "after"] }
        try await Task.sleep(for: .milliseconds(500))
        let pressed = try await js("return pressed") as? [String]
        XCTAssertEqual(pressed, ["before", "after"])

        // While the page is loaded again, it waits.
        try await js("globalThis.connected = false; setTimeout(() => location.reload()); return true;")
        try await connected()
        notifications.pressed("while loading")
        try await js("""
            globalThis.pressed = [];
            gashoHost.onNotificationOpened((id) => pressed.push(id));
            return true;
            """)
        try await eventually("the one while loading") {
            try await self.js("return pressed") as? [String] == ["while loading"]
        }
    }

    // 10

    func testThePageDoesNotLeaveAndLinksOpenOutside() async throws {
        try await js("location.href = 'https://example.com/a'; return true;")
        try await eventually("the first link") { self.outside.count == 1 }
        let opened = try await js("return window.open('http://example.com/b', '_blank') === null")
        XCTAssertEqual(opened as? Bool, true)
        try await eventually("the second link") { self.outside.count == 2 }
        // Long after any finger.
        try await js("setTimeout(() => window.open('mailto:a@example.com'), 1000); return true;")
        try await eventually("the third link") { self.outside.count == 3 }
        // Neither the web nor mail: nowhere.
        try await js("window.open('tel:117'); location.href = 'data:text/html,x'; return true;")
        try await js("window.open('gasho://app/index.html'); return true;")
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(outside.map(\.absoluteString),
                       ["https://example.com/a", "http://example.com/b", "mailto:a@example.com"])
        let here = try await js("return location.href + connected")
        XCTAssertEqual(here as? String, "gasho://app/index.htmltrue")
    }

    func testAFrameInThePageIsRefused() async throws {
        let answer = try await js("""
            const frame = document.createElement("iframe");
            document.body.append(frame);
            const handler = frame.contentWindow.webkit?.messageHandlers?.gashoHost;
            if (!handler) return "no handler";
            try {
              await handler.postMessage({ type: "start" });
              return "answered";
            } catch (error) {
              return `refused: ${error?.message ?? error}`;
            }
            """) as? String
        XCTAssertTrue(answer == "no handler" || answer?.hasPrefix("refused") == true, answer ?? "nil")
    }

    func testUnknownMessagesAreRefused() async throws {
        let refused = try await js("""
            const post = (message) => webkit.messageHandlers.gashoHost.postMessage(message)
              .then(() => "answered", () => "refused");
            return [await post({ type: "other" }), await post("start"), await post({ type: "http", url: "file:///etc/passwd" })];
            """) as? [String]
        XCTAssertEqual(refused, ["refused", "refused", "refused"])
    }

    // The clipboard, and what WKWebView gives by itself

    func testTheClipboardIsTheIPhones() async throws {
        try await js("await navigator.clipboard.writeText('写した文 📋'); return true;")
        XCTAssertEqual(UIPasteboard.general.string, "写した文 📋")
        let text = try await js("""
            const [item] = await navigator.clipboard.read();
            return `${item.types} ${await (await item.getType("text/plain")).text()}`;
            """)
        XCTAssertEqual(text as? String, "text/plain 写した文 📋")

        let png = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { _ in }.pngData())
        UIPasteboard.general.setData(png, forPasteboardType: "public.png")
        let image = try await js("""
            const [item] = await navigator.clipboard.read();
            return `${item.types} ${(await item.getType("image/png")).size}`;
            """)
        XCTAssertEqual(image as? String, "image/png \(png.count)")
    }

    /// GPUI takes a page without the focus for a window that is not in use.
    func testAPageNoFingerHasTouchedHasTheFocus() async throws {
        let focus = try await js("return document.visibilityState === 'visible' && document.hasFocus()")
        XCTAssertEqual(focus as? Bool, true)
    }

    /// Not a check: what WebKit's own parts do here, for CONTRIBUTING.md (ci/sim-test.sh puts it in the job's summary).
    func testWhatWKWebViewGivesByItself() async throws {
        // WebKit takes what the shell runs for a finger's tap, for some seconds.
        let json = try await js("""
            const clipboardAsFromATap = await facts();
            await new Promise((resolve) => setTimeout(resolve, 8000));
            return JSON.stringify({
              secureContext: isSecureContext,
              crossOriginIsolated,
              visibilityState: document.visibilityState,
              hasFocus: Document.prototype.hasFocus.call(document),
              base64: typeof Uint8Array.fromBase64 === "function" && typeof Uint8Array.prototype.toBase64 === "function",
              clipboardAsFromATap,
              clipboardWithoutATap: await facts(),
            }, null, 2);
            """) as? String
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        try Data(XCTUnwrap(json).utf8).write(to: caches.appendingPathComponent("page-facts.json"))
    }
}
