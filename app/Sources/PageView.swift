// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import SwiftUI
import WebKit

/// The WKWebView with the page, its custom scheme and its one message handler.
struct PageView: UIViewRepresentable {
    func makeCoordinator() -> Page {
        Page()
    }

    func makeUIView(context: Context) -> WKWebView {
        context.coordinator.webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}
}

/// Owns the web view, and pushes the app's memory and Low Power Mode to the page once a second.
@MainActor
final class Page: NSObject, WKNavigationDelegate {
    static let start = URL(string: "gasho://app/index.html")!

    let webView: WKWebView
    private var statusTimer: Timer?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(SchemeHandler(), forURLScheme: "gasho")
        let content = configuration.userContentController
        // What the page is given before its scripts run: when the app's process started, for the time to the first
        // frame, the app's memory (filled in by the timer, which also adds `lowPower`), and whether to touch its own
        // screen once it has reported (CI launches the app with -GashoExercise: ci/sim-smoke.sh).
        let exercise = ProcessInfo.processInfo.arguments.contains("-GashoExercise")
        content.addUserScript(WKUserScript(
            source: "globalThis.gashoShell = { launchedAtMs: \(Launch.processStartMs), memory: \"\", exercise: \(exercise) };",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .page
        ))
        content.addScriptMessageHandler(Adapter(), contentWorld: .page, name: "gasho")

        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()

        webView.navigationDelegate = self
        // GPUI scrolls its own screen; the web view's scroll view would only move the canvas.
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.backgroundColor = .white
        webView.isOpaque = true
        // Safari's Web Inspector can open the page on a phone connected to a Mac.
        webView.isInspectable = true
        webView.load(URLRequest(url: Self.start))

        statusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pushStatus() }
        }
    }

    private func pushStatus() {
        let memory = Self.jsString(Memory.footprintText())
        // WebKit draws at half its rate then, about 30 fps; the page shows it next to its own.
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        webView.evaluateJavaScript(
            "globalThis.gashoShell && Object.assign(globalThis.gashoShell, { memory: \(memory), lowPower: \(lowPower) });",
            completionHandler: nil
        )
    }

    private static func jsString(_ text: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [text])
        let array = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return "\(array)[0]"
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let frame = webView.frame
        let insets = webView.safeAreaInsets
        EventLog.shared.write("page-loaded", [
            "url": webView.url?.absoluteString ?? "",
            // The web view's size in points and the screen's scale: the canvas should come out at this times that.
            "frame": [frame.origin.x, frame.origin.y, frame.width, frame.height],
            "scale": webView.window?.screen.scale ?? webView.traitCollection.displayScale,
            "safeArea": [insets.top, insets.left, insets.bottom, insets.right],
        ])
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        EventLog.shared.write("navigation-failed", ["error": "\(error)"])
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        EventLog.shared.write("navigation-failed", ["error": "\(error)"])
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // WebKit's page process ended (for one, jetsam took it for its memory): note it and start again.
        EventLog.shared.write("web-process-terminated", [:])
        webView.load(URLRequest(url: Self.start))
    }
}
