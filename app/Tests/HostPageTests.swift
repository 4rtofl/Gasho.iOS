// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import UIKit
import UserNotifications
import WebKit
import XCTest

@testable import GashoCanary

/// The iPhone as the notifications see it: its question to the person cannot be answered on the simulator.
@MainActor
private final class Phone {
    var allowed = false
    /// Thrown in place of an answer.
    var error: Error?
    var asked = 0
    var badge = 0
    var posted: [UNNotificationRequest] = []

    var system: HostNotifications.System {
        HostNotifications.System(
            ask: {
                self.asked += 1
                if let error = self.error {
                    throw error
                }
                return self.allowed
            },
            add: { self.posted.append($0) },
            // As iOS does: without permission there is no badge, and no word of it.
            setBadge: { self.badge = self.allowed ? $0 : self.badge }
        )
    }
}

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
    private var host: Host?
    private var root = URL(fileURLWithPath: "/")
    private var outside: [URL] = []
    private var log = RunLog.shared

    override func setUp() async throws {
        store.remove()
        notifications = HostNotifications()
        outside = []
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        log = RunLog(directory: root.appendingPathComponent("logs"))
        try FileManager.default.copyItem(at: SchemeHandler.bundled.appendingPathComponent("host.mjs"),
                                         to: root.appendingPathComponent("host.mjs"))
        try Data(Self.html.utf8).write(to: root.appendingPathComponent("index.html"))
        try await openPage()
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

    /// A page of its own, as when the app starts.
    private func openPage(sockets: HostSockets? = nil) async throws {
        page?.webView.removeFromSuperview()
        let host = Host(store: store, notifications: notifications, sockets: sockets ?? HostSockets(), log: log)
        self.host = host
        let page = Page(root: root, host: host)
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
        try await eventually("connected") {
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
              redirects: "manual", connectTimeoutMs: 60000, timeoutMs: 90000, maxBytes: 100000,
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
                redirects: "follow", connectTimeoutMs: 60000, timeoutMs: 90000, maxBytes: 100 });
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
              const socket = gashoHost.webSocket({ url, headers: [["cookie", cookie]], connectTimeoutMs: 60000 }, (event) => {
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
              gashoHost.webSocket({ url: closing, headers: [], connectTimeoutMs: 60000 }, (event) => {
                if (event.type !== "open") resolve(event);
              });
            });
            const failed = await new Promise((resolve) => {
              gashoHost.webSocket({ url: denying, headers: [], connectTimeoutMs: 60000 }, resolve);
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
        try await eventually("a new page") {
            (try? await self.js("return connected === true && globalThis.before === undefined")) as? Bool == true
        }
    }

    // 4rtofl/Gasho.iOS#46: what the app tells of itself, in the run log

    /// As the app's panic hook does, the last thing it runs: the line, then `failed` (Gasho.GPUI's docs/web-host.md).
    func testThePanicOfTheAppIsInTheRunLogWithItsReason() async throws {
        let why = "panicked at src/app.rs:12:5: no such tile: 7"
        try await js("""
            gashoHost.log({ level: "error", from: "panic", text: why });
            gashoHost.failed(why);
            return true;
            """, ["why": why])
        try await eventually("the app stopped") { try runLogLines(self.log).count == 2 }
        let lines = try runLogLines(log)
        XCTAssertEqual(lines[0]["level"], "error")
        XCTAssertEqual(lines[0]["from"], "panic")
        XCTAssertEqual(lines[0]["text"], why)
        XCTAssertEqual(lines[1]["level"], "error")
        XCTAssertEqual(lines[1]["from"], "shell")
        // What an app that tells no lines leaves.
        XCTAssertEqual(lines[1]["text"], "the app stopped at src/app.rs:12:5: no such tile 7")
    }

    func testTheTokenInTheSettingsIsNotInTheRunLog() async throws {
        try await js("""
            await gashoHost.saveConfig(JSON.stringify({ hub: { token: "plain words of a token" } }));
            gashoHost.log({ level: "warn", from: "hub", text: "sent plain words of a token" });
            return true;
            """)
        try await eventually("the line") { try runLogLines(self.log).count == 1 }
        XCTAssertEqual(try runLogLines(log)[0]["text"], "sent …")

        // Read from the Keychain as the page starts, by another start of the app.
        log = RunLog(directory: root.appendingPathComponent("logs"))
        try await openPage()
        try await js("gashoHost.log({ level: 'warn', from: 'hub', text: 'again plain words of a token' }); return true;")
        try await eventually("the next line") { try runLogLines(self.log).count == 2 }
        XCTAssertEqual(try runLogLines(log)[1]["text"], "again …")
    }

    func testALineOfAnotherFormIsRefused() async throws {
        let answers = try await js("""
            const post = (line) => webkit.messageHandlers.gashoHost.postMessage({ type: "log", ...line })
              .then(() => "answered", () => "refused");
            return [
              await post({ level: "fatal", from: "x", text: "x" }),
              await post({ level: "error", from: "x" }),
              await post({ level: "info", from: "x", text: "x" }),
            ];
            """) as? [String]
        XCTAssertEqual(answers, ["refused", "refused", "answered"])
        XCTAssertEqual(try runLogLines(log).count, 1)
    }

    func testThatThePagesProcessEndedIsInTheRunLog() async throws {
        let page = try XCTUnwrap(page)
        page.webViewWebContentProcessDidTerminate(page.webView)
        XCTAssertEqual(try runLogLines(log).map { $0["level"] }, ["error"])
        try await connected()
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

    // 11 of #14

    func testThePersonAllowsNotificationsAndTheBadgeGivenBeforeShows() async throws {
        let phone = Phone()
        notifications.system = phone.system
        try await js("gashoHost.setBadge(2); gashoHost.setBadge(3); return true;")
        phone.allowed = true
        let answer = try await js("return `${await gashoHost.allowNotifications()}`")
        XCTAssertEqual(answer as? String, "undefined")
        XCTAssertEqual(phone.asked, 1)
        XCTAssertEqual(phone.badge, 3)
        XCTAssertEqual(try logged("host-allow-notifications").last as? [String: Bool], ["allowed": true])
    }

    /// The app asks at each start with the notifications on.
    func testAskingAgainLeavesTheBadgeAsItIs() async throws {
        let phone = Phone()
        phone.allowed = true
        phone.badge = 5
        notifications.system = phone.system
        try await js("await gashoHost.allowNotifications(); return true;")
        XCTAssertEqual(phone.asked, 1)
        XCTAssertEqual(phone.badge, 5, "none was given since the start")

        try await js("gashoHost.setBadge(2); await gashoHost.allowNotifications(); return true;")
        XCTAssertEqual(phone.badge, 2)
    }

    /// iOS may also throw for a refusal, with a text that does not say where to allow them.
    func testARefusalThatIOSThrowsSaysWhereToAllowThem() async throws {
        let phone = Phone()
        phone.error = UNError(.notificationsNotAllowed)
        notifications.system = phone.system
        let reasons = try await js("""
            const reason = (promise) => promise.then(() => "allowed", (error) => error.message);
            return [
              await reason(gashoHost.allowNotifications()),
              await reason(gashoHost.notify({ id: "1", title: "", body: "" })),
            ];
            """) as? [String]
        let reason = "通知が許されていません（iPhone の「設定」で許せます）"
        XCTAssertEqual(reasons, [reason, reason])

        phone.error = UNError(.notificationInvalidNoContent)
        let other = try await js("""
            return gashoHost.allowNotifications().then(() => "allowed", (error) => error.message);
            """) as? String
        XCTAssertEqual(other?.hasPrefix("通知を出せません："), true, other ?? "nil")
    }

    func testThePersonRefusesNotifications() async throws {
        let phone = Phone()
        notifications.system = phone.system
        let reasons = try await js("""
            const reason = (promise) => promise.then(() => "allowed", (error) => error.message);
            return [
              await reason(gashoHost.allowNotifications()),
              await reason(gashoHost.notify({ id: "1", title: "", body: "" })),
            ];
            """) as? [String]
        let reason = "通知が許されていません（iPhone の「設定」で許せます）"
        XCTAssertEqual(reasons, [reason, reason])
        XCTAssertTrue(phone.posted.isEmpty)
        XCTAssertEqual(try logged("host-allow-notifications").last as? [String: Bool], ["allowed": false])
    }

    /// The message itself goes to the page's own screen; the event log gets what may be logged of it (StopReason).
    func testWhyTheAppStoppedIsLogged() async throws {
        // The event log is one for all the tests.
        let before = try logged("host-failed").count
        try await js("""
            gashoHost.failed(`アプリが止まりました: panicked at src/main.rs:5:7:
            called \\`Result::unwrap()\\` on an \\`Err\\` value: "Unable to create program object" ${cookie}`);
            return true;
            """, ["cookie": Server.cookie])
        try await eventually("host-failed") { try logged("host-failed").count > before }
        XCTAssertEqual(try logged("host-failed").last as? [String: String], [
            "place": "src/main.rs:5:7",
            "reason": "called Result::unwrap on an Err value Unable to create program object",
        ])
    }

    /// Without it, WebKit takes WebGL away from a page whose first shaders take more than 15 s, as on CI's Macs.
    func testTheSimulatorsWebKitWaitsForASlowGPU() throws {
        let preferences = try XCTUnwrap(page).webView.configuration.preferences
        XCTAssertEqual(SimulatorWebKit.waitsForTheGPU(preferences), true)
        XCTAssertEqual(SimulatorWebKit.waitsForTheGPU(WKPreferences()), false, "not by itself")
    }

    // 12 of #14

    private func post(_ name: Notification.Name) {
        NotificationCenter.default.post(name: name, object: UIApplication.shared)
    }

    func testATextInTheBackgroundReachesThePageWhichNotifies() async throws {
        let phone = Phone()
        phone.allowed = true
        notifications.system = phone.system
        try await js("""
            globalThis.heard = [];
            await new Promise((resolve) => {
              globalThis.socket = gashoHost.webSocket({ url, headers: [], connectTimeoutMs: 60000 }, (event) => {
                heard.push(event.type);
                if (heard.length === 2) resolve();
                // Not at once, as the app: a page that is stopped runs no timer.
                if (heard.length === 3) setTimeout(() => gashoHost.notify({ id: "s1", title: "題", body: event.data }), 1500);
              });
            });
            return true;
            """, ["url": Server.socket("/ws/echo").absoluteString])
        let host = try XCTUnwrap(host)
        XCTAssertEqual(host.holds, 0)

        post(UIApplication.didEnterBackgroundNotification)
        defer { post(UIApplication.willEnterForegroundNotification) }
        XCTAssertEqual(host.holds, 1)
        host.sockets.send(1, "gasho-secret-text")
        try await eventually("a notification") { !phone.posted.isEmpty }
        XCTAssertEqual(phone.posted.map(\.identifier), ["s1"])
        XCTAssertEqual(phone.posted.first?.content.body, "gasho-secret-text")
        XCTAssertEqual(host.holds, 1, "the page is kept running")
        let event = try XCTUnwrap(logged("host-notify").last)
        XCTAssertEqual(Set(event.keys), ["posted", "backgroundMs"])
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(event["backgroundMs"] as? Int), 1500)

        post(UIApplication.willEnterForegroundNotification)
        try await eventually("let go") { host.holds == 0 }
        let heard = try await js("return heard")
        XCTAssertEqual(heard as? [String], ["open", "text", "text"], "the WebSocket goes on")

        try await js("await gashoHost.notify({ id: 's2', title: '', body: '' }); return true;")
        XCTAssertEqual(try logged("host-notify").last?.keys.sorted(), ["posted"], "in the foreground")
    }

    func testThePageIsLetGoOnceTheSocketsAreClosed() async throws {
        try await openPage(sockets: HostSockets(backgroundGrace: 0.3))
        let host = try XCTUnwrap(host)
        post(UIApplication.didEnterBackgroundNotification)
        defer { post(UIApplication.willEnterForegroundNotification) }
        XCTAssertEqual(host.holds, 1)
        try await eventually("let go") { host.holds == 0 }
        XCTAssertNotNil(host.sockets.backgroundMs, "still in the background")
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
