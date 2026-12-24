// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import Foundation
import WebKit

/// What the prototype's page (web/index.js, `post`) tells the shell for CI: the message handler `gasho`. It takes two
/// kinds of message and refuses any other. What the page asks of the iPhone goes through `gashoHost` (Host).
///
/// - `firstFrame`: the page drew its first frame at the screen's size.
/// - `report`: the plugin's parts and the Keychain round trip, before GPUI starts (for CI to check:
///   ci/check-events.py), that the wasm module started (`main`), that GPUI opened its window and asked for its first
///   frame (`gpuiFrame`), the values the screen shows after it (`shown`), what it touched on its own screen
///   (`exercise`, under CI), what helps find why the screen stays blank or slow (`diagnostics`, `timeline`), or why
///   it stopped (`pageError`).
///
/// Every message goes to the event log (EventLog), which CI reads on the simulator.
@MainActor
final class Adapter: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard PageLinks.isPage(message.frameInfo) else {
            return (nil, "アプリのページからではないので、受け付けません")
        }
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else {
            return (nil, "知らせの形が違います")
        }
        switch type {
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
}
