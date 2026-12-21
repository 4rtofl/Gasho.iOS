// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import Foundation
import UserNotifications
import WebKit

/// The page's only way into the app: the message handler `gasho` (web/index.js, `post`). It takes four kinds of
/// message and refuses any other:
///
/// - `notify`: posts a local notification, asking for permission the first time.
/// - `keychain`: `set` writes a value to the Keychain, `get` reads it back.
/// - `firstFrame`: the page drew its first frame at the screen's size.
/// - `report`: the plugin's parts and the Keychain round trip, before GPUI starts (for CI to check:
///   ci/check-events.py), that the wasm module started (`main`), that GPUI opened its window and asked for its first
///   frame (`gpuiFrame`), the values the screen shows after it (`shown`), what it touched on its own screen
///   (`exercise`, under CI), what helps find why the screen stays blank or slow (`diagnostics`, `timeline`), or why
///   it stopped (`pageError`).
///
/// Every message and what came of it goes to the event log (EventLog), which CI reads on the simulator.
@MainActor
final class Adapter: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else {
            return (nil, "知らせの形が違います")
        }
        switch type {
        case "notify":
            return await notify(title: body["title"] as? String ?? "", body: body["body"] as? String ?? "")
        case "keychain":
            return keychain(body)
        case "firstFrame":
            var fields = body
            fields.removeValue(forKey: "type")
            fields["shellSinceLaunchMs"] = Launch.sinceProcessStartMs()
            EventLog.shared.write("first-frame", fields)
            return (nil, nil)
        case "report":
            let values = body["values"] as? [String: Any] ?? [:]
            let name = values["pageError"] != nil ? "page-error"
                : values["exercise"] != nil ? "exercise"
                : values["main"] != nil ? "main"
                : values["gpuiFrame"] != nil ? "gpui-frame"
                : values["shown"] != nil ? "shown"
                : values["diagnostics"] != nil ? "diagnostics"
                : values["timeline"] != nil ? "timeline"
                : "report"
            EventLog.shared.write(name, values)
            return (nil, nil)
        default:
            EventLog.shared.write("refused", ["type": type])
            return (nil, "受け付けない知らせです：\(type)")
        }
    }

    private func notify(title: String, body: String) async -> (Any?, String?) {
        let center = UNUserNotificationCenter.current()
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            EventLog.shared.write("notify-permission", ["granted": granted])
            guard granted else {
                return ("通知が許されていません（設定のアプリから許せます）", nil)
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: UUID().uuidString,
                content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
            )
            try await center.add(request)
            EventLog.shared.write("notify", ["title": title])
            return ("1 秒後に出します", nil)
        } catch {
            return (nil, "通知を出せません：\(error.localizedDescription)")
        }
    }

    private func keychain(_ body: [String: Any]) -> (Any?, String?) {
        guard let key = body["key"] as? String, !key.isEmpty else {
            return (nil, "Keychain の key がありません")
        }
        switch body["op"] as? String {
        case "set":
            let value = body["value"] as? String ?? ""
            let status = Keychain.write(value, for: key)
            EventLog.shared.write("keychain-set", ["key": key, "value": value, "status": Int(status)])
            return status == errSecSuccess ? (nil, nil) : (nil, "Keychain に書けません：OSStatus \(status)")
        case "get":
            let (value, status) = Keychain.read(key)
            EventLog.shared.write("keychain-get", ["key": key, "value": value.map { $0 as Any } ?? NSNull(), "status": Int(status)])
            return status == errSecSuccess ? (value, nil) : (nil, "Keychain から読めません：OSStatus \(status)")
        default:
            return (nil, "Keychain の op は set か get です")
        }
    }
}
