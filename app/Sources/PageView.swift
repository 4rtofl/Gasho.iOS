// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import SwiftUI
import WebKit

/// The WKWebView with the page.
struct PageView: UIViewRepresentable {
    func makeCoordinator() -> Page {
        Page(root: SchemeHandler.bundled, host: Host(store: HostStore(), notifications: .shared, sockets: HostSockets()))
    }

    func makeUIView(context: Context) -> WKWebView {
        context.coordinator.webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}
}

/// Owns the web view with its custom scheme and its message handler, `gashoHost` (Host).
///
/// The web view shows the app's own page only. A link to elsewhere opens in the iPhone's default browser.
@MainActor
final class Page: NSObject, WKNavigationDelegate, WKUIDelegate {
    static let start = URL(string: "gasho://app/index.html")!

    let webView: WKWebView
    private let log: RunLog
    /// Opens a link outside the app. Tests take the URL instead.
    var openOutside: @MainActor (URL) -> Void = { UIApplication.shared.open($0) }

    init(root: URL, host: Host) {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(SchemeHandler(root: root), forURLScheme: "gasho")
        // The app may open a link after the finger's tap is over, when WebKit no longer lets `window.open` through.
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        #if targetEnvironment(simulator)
        SimulatorWebKit.waitForTheGPU(configuration.preferences)
        #endif
        configuration.userContentController.addScriptMessageHandler(host, contentWorld: .page, name: Host.name)

        log = host.log
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()

        host.webView = webView
        webView.navigationDelegate = self
        webView.uiDelegate = self
        // GPUI scrolls its own screen; the web view's scroll view would only move the canvas.
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        // The page's own ground, from before it is loaded: an opaque web view is white until then.
        webView.isOpaque = false
        webView.backgroundColor = UIColor(named: "Background")
        // Safari's Web Inspector can open the page on a phone connected to a Mac. Only while the app is on TestFlight
        // alone (CONTRIBUTING.md, "審査に出す前に外すもの").
        webView.isInspectable = true
        webView.load(URLRequest(url: Self.start))
    }

    // The `async` form, which is told apart from the others by its name alone: a near miss of the delegate's optional
    // methods is never called.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        let url = navigationAction.request.url
        guard let frame = navigationAction.targetFrame else {
            // A new window: `createWebViewWith` comes next.
            return .allow
        }
        if PageLinks.isPage(url) {
            return .allow
        }
        if frame.isMainFrame {
            leave(to: url)
        }
        return .cancel
    }

    /// `window.open`, and a link with a target. The app has no other window: the page gets null.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        leave(to: navigationAction.request.url)
        return nil
    }

    private func leave(to url: URL?) {
        guard let url, PageLinks.opensOutside(url) else {
            EventLog.shared.write("link", ["opened": false])
            return
        }
        EventLog.shared.write("link", ["opened": true])
        openOutside(url)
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

    /// Not the error's text, which has the URL.
    private func failed(_ error: Error) {
        let error = error as NSError
        log.write(.error, from: "shell", "the page could not be loaded: \(error.domain) \(error.code)")
        EventLog.shared.write("navigation-failed", ["domain": error.domain, "code": error.code])
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // WebKit's page process ended (for one, jetsam took it for its memory): note it and start again.
        EventLog.shared.write("web-process-terminated", [:])
        log.write(.error, from: "shell", "WebKit's process of the page ended: the page is loaded again")
        webView.load(URLRequest(url: Self.start))
    }
}
