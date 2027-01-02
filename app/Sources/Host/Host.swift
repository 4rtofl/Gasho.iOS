// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import Foundation
import UIKit
import WebKit

/// Why the shell did not do what the page asked: the promise the page got rejects with `message`. It goes to the app's
/// screen, so it says nothing of the settings, the headers or the cookie.
struct HostFailure: Error, Equatable {
    let message: String

    init(_ message: String) {
        self.message = message
    }
}

/// Swift's side of `globalThis.gashoHost`, what Gasho.GPUI's app asks of the iPhone: the message handler `gashoHost`.
/// web/host.mjs is the page's side and lists the messages. Only the app's own page may call it: the main frame of
/// gasho://app.
///
/// The device's token is in the settings, in the requests' headers and in some answers. The event log gets only what
/// kind of thing happened and how it came out, never a value, a header or a URL; of the message the app stopped with,
/// only its harmless words (StopReason). The run log gets those too, and what the app says of itself (`log`), with the
/// tokens it knows of hidden (RunLog).
@MainActor
final class Host: NSObject, WKScriptMessageHandlerWithReply {
    static let name = "gashoHost"

    typealias Reply = @MainActor (Any?, String?) -> Void

    /// Where the events go. The web view holds its message handlers, so it is not held here.
    weak var webView: WKWebView?

    let sockets: HostSockets
    let files: HostFiles
    let log: RunLog
    private let http: HostHTTP
    private let store: HostStore
    private let notifications: HostNotifications
    /// The calls that keep the page running in the background and have not ended (`keepRunning`).
    private(set) var holds = 0

    init(store: HostStore, notifications: HostNotifications, sockets: HostSockets, log: RunLog = .shared) {
        self.store = store
        self.notifications = notifications
        self.sockets = sockets
        self.log = log
        let http = HostHTTP()
        self.http = http
        files = HostFiles(http: http)
        super.init()
        sockets.emit = { [weak self] id, event in
            self?.emit(["type": "socket", "id": id, "event": event.message])
        }
        sockets.keepRunning = { [weak self] keep in
            self?.keepRunning(keep)
        }
    }

    // Not the `async` form: the messages (the settings' saves, the texts of a WebSocket) are to be taken in the order
    // the page posted them.
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
    ) {
        guard PageLinks.isPage(message.frameInfo) else {
            EventLog.shared.write("host-refused", ["reason": "frame"])
            replyHandler(nil, "アプリのページからではないので、受け付けません")
            return
        }
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else {
            EventLog.shared.write("host-refused", ["reason": "shape"])
            replyHandler(nil, "知らせの形が違います")
            return
        }
        take(type, body, reply: replyHandler)
    }

    private func take(_ type: String, _ body: [String: Any], reply: @escaping Reply) {
        let text = { (key: String) in body[key] as? String ?? "" }
        switch type {
        case "start":
            start(reply)
        case "saveConfig":
            saveConfig(body["json"] as? String, reply)
        case "http":
            send(body, reply)
        case "socketOpen":
            openSocket(body, reply)
        case "socketSend":
            if let id = body["id"] as? Int {
                sockets.send(id, text("text"))
            }
            reply(nil, nil)
        case "socketClose":
            if let id = body["id"] as? Int {
                sockets.close(id)
            }
            reply(nil, nil)
        case "pickFiles":
            files.pick { result in
                switch result {
                case let .success(files):
                    EventLog.shared.write("host-pick", ["files": files.count])
                    reply(files.map { ["name": $0.name, "mime": $0.mime, "body": $0.data.base64EncodedString()] }, nil)
                case let .failure(failure):
                    EventLog.shared.write("host-pick", ["failed": true])
                    reply(nil, failure.message)
                }
            }
        case "shareFile":
            guard let url = HostHTTP.url(body["url"]) else {
                reply(nil, "共有するファイルの URL が違います")
                return
            }
            files.share(url, headers: HostHTTP.headers(body["headers"]), name: text("name")) { result in
                switch result {
                case let .success(shared):
                    EventLog.shared.write("host-share", ["shared": shared])
                    reply(shared, nil)
                case let .failure(failure):
                    EventLog.shared.write("host-share", ["failed": true])
                    reply(nil, failure.message)
                }
            }
        case "allowNotifications":
            Task {
                do {
                    try await notifications.allow()
                    EventLog.shared.write("host-allow-notifications", ["allowed": true])
                    reply(nil, nil)
                } catch {
                    EventLog.shared.write("host-allow-notifications", ["allowed": false])
                    reply(nil, HostNotifications.reason(error))
                }
            }
        case "notify":
            let background = sockets.backgroundMs
            let log = { (posted: Bool) in
                var fields: [String: Any] = ["posted": posted]
                // Not there in the foreground.
                fields["backgroundMs"] = background
                EventLog.shared.write("host-notify", fields)
            }
            Task {
                do {
                    try await notifications.post(id: text("id"), title: text("title"), body: text("body"))
                    log(true)
                    reply(nil, nil)
                } catch {
                    log(false)
                    reply(nil, HostNotifications.reason(error))
                }
            }
        case "notificationsOpened":
            notifications.listen { [weak self] id in
                self?.emit(["type": "notificationOpened", "id": id])
            }
            reply(nil, nil)
        case "setBadge":
            notifications.setBadge(body["count"] as? Int ?? 0)
            reply(nil, nil)
        case "clipboardWrite":
            UIPasteboard.general.string = text("text")
            reply(nil, nil)
        case "clipboardRead":
            reply(Self.clipboard(UIPasteboard.general), nil)
        case "log":
            guard let level = RunLog.Level(rawValue: text("level")), let line = body["text"] as? String else {
                EventLog.shared.write("host-refused", ["reason": "shape"])
                reply(nil, "ログの行の形が違います")
                return
            }
            log.write(level, from: text("from"), line)
            reply(nil, nil)
        case "running", "ready":
            // `at`, which every event has, is the time since the app was launched (EventLog).
            EventLog.shared.write("host-\(type)", [:])
            reply(nil, nil)
        case "failed":
            let why = StopReason.loggable(text("message"))
            EventLog.shared.write("host-failed", why)
            // The whole of it is in the line the app told before (`log`), if it did.
            log.write(.error, from: "shell", "the app stopped at \(why["place"] ?? "…"): \(why["reason"] ?? "")")
            reply(nil, nil)
        default:
            EventLog.shared.write("host-refused", ["reason": "type"])
            reply(nil, "受け付けない知らせです")
        }
    }

    /// A page begins, for the first time or again (WebKit's process may end and the page be loaded once more): what an
    /// earlier one left open is of no use to it.
    private func start(_ reply: @escaping Reply) {
        http.cancelAll()
        sockets.closeAll()
        notifications.stopListening()
        do {
            let config = try store.read()
            if let config {
                log.redactor.addSecrets(ofSettings: config)
            }
            EventLog.shared.write("host-start", ["config": config == nil ? "none" : "saved"])
            reply(["deviceName": UIDevice.current.name, "config": config.map { $0 as Any } ?? NSNull()], nil)
        } catch {
            EventLog.shared.write("host-start", ["config": "failed"])
            let why = (error as? HostFailure)?.message ?? "設定を読めません"
            log.write(.error, from: "shell", why)
            reply(nil, why)
        }
    }

    private func saveConfig(_ json: String?, _ reply: Reply) {
        guard let json else {
            reply(nil, "保存する設定がありません")
            return
        }
        log.redactor.addSecrets(ofSettings: json)
        do {
            try store.write(json)
            EventLog.shared.write("host-save", ["saved": true])
            reply(nil, nil)
        } catch {
            EventLog.shared.write("host-save", ["saved": false])
            let why = (error as? HostFailure)?.message ?? "設定を保存できません"
            log.write(.error, from: "shell", why)
            reply(nil, why)
        }
    }

    private func send(_ body: [String: Any], _ reply: @escaping Reply) {
        guard let request = HostHTTP.Request(body) else {
            reply(nil, "HTTP の要求の形が違います")
            return
        }
        http.send(request) { result in
            switch result {
            case let .success(response):
                reply([
                    "status": response.status,
                    "headers": response.headers.map { [$0.name, $0.value] },
                    "body": response.body.base64EncodedString(),
                ], nil)
            case let .failure(failure):
                EventLog.shared.write("host-http", ["failed": true])
                reply(nil, failure.message)
            }
        }
    }

    private func openSocket(_ body: [String: Any], _ reply: Reply) {
        guard let id = body["id"] as? Int, let url = HostHTTP.url(body["url"]) else {
            reply(nil, "WebSocket の URL が違います")
            return
        }
        sockets.open(
            id,
            url: url,
            headers: HostHTTP.headers(body["headers"]),
            connectTimeout: HostHTTP.seconds(body["connectTimeoutMs"]) ?? 10
        )
        reply(nil, nil)
    }

    private func emit(_ event: [String: Any]) {
        // In the order of the calls. As an argument, not written into the script: a session's history has some MiB.
        webView?.callAsyncJavaScript(
            "globalThis.gashoHostEvent?.(event);",
            arguments: ["event": event],
            in: nil,
            in: .page,
            completionHandler: nil
        )
    }

    /// WebKit stops the process of a page that is out of sight, but not while a call into the page waits for its answer.
    /// So one waits, for as long as the page is to go on in the background.
    private func keepRunning(_ keep: Bool) {
        guard let webView else {
            return
        }
        guard keep else {
            webView.callAsyncJavaScript(
                "globalThis.gashoHostLetGo?.();",
                arguments: [:],
                in: nil,
                in: .page,
                completionHandler: nil
            )
            return
        }
        holds += 1
        webView.callAsyncJavaScript(
            "await new Promise((letGo) => { globalThis.gashoHostLetGo = letGo; });",
            arguments: [:],
            in: nil,
            in: .page
        ) { [weak self] _ in
            // Also when the page went away.
            self?.holds -= 1
        }
    }

    /// What is on the clipboard, as the page's `navigator.clipboard.read()` gives it: the text, or else the image, in a
    /// kind GPUI reads.
    private static func clipboard(_ pasteboard: UIPasteboard) -> [[String: Any]] {
        if pasteboard.hasStrings, let text = pasteboard.string {
            return [["mime": "text/plain", "text": text]]
        }
        for (type, mime) in [("public.png", "image/png"), ("public.jpeg", "image/jpeg")] {
            if let data = pasteboard.data(forPasteboardType: type) {
                return [["mime": mime, "body": data.base64EncodedString()]]
            }
        }
        if pasteboard.hasImages, let data = pasteboard.image?.pngData() {
            return [["mime": "image/png", "body": data.base64EncodedString()]]
        }
        return []
    }
}

/// Runs `action` after `seconds`, unless the task it gives is cancelled first.
@MainActor
func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Task<Void, Never> {
    Task {
        try? await Task.sleep(for: .seconds(seconds))
        if !Task.isCancelled {
            action()
        }
    }
}
