// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import Foundation
import UniformTypeIdentifiers
import WebKit

/// Serves gasho://app/<path> from the page the app bundles (the folder `web`, from web/dist), with the content types
/// the browser checks (WebAssembly.compileStreaming needs application/wasm, module scripts a JavaScript type).
///
/// It also sends COOP and COEP, which make the page cross-origin isolated. The app runs on one thread and does not need
/// it; a page with threads (SharedArrayBuffer) would.
final class SchemeHandler: NSObject, WKURLSchemeHandler {
    /// The page the app bundles.
    static let bundled = Bundle.main.resourceURL!.appendingPathComponent("web", isDirectory: true)

    private let root: URL

    init(root: URL) {
        self.root = root.standardizedFileURL
    }

    private static let types: [String: String] = [
        "html": "text/html; charset=utf-8",
        "js": "text/javascript; charset=utf-8",
        "mjs": "text/javascript; charset=utf-8",
        "wasm": "application/wasm",
        "json": "application/json",
        "css": "text/css; charset=utf-8",
        "otf": "font/otf",
        "ttf": "font/ttf",
        "txt": "text/plain; charset=utf-8",
        "svg": "image/svg+xml",
        "png": "image/png",
    ]

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else {
            task.didFailWithError(URLError(.badURL))
            return
        }
        let path = url.path.isEmpty || url.path == "/" ? "index.html" : String(url.path.drop(while: { $0 == "/" }))
        let file = root.appendingPathComponent(path).standardizedFileURL
        // Nothing outside the page's folder.
        guard file.path.hasPrefix(root.path + "/"), let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            respond(task, url: url, status: 404, type: "text/plain; charset=utf-8", body: Data("not found: \(path)".utf8))
            return
        }
        let type = Self.types[file.pathExtension.lowercased()]
            ?? UTType(filenameExtension: file.pathExtension)?.preferredMIMEType
            ?? "application/octet-stream"
        respond(task, url: url, status: 200, type: type, body: data)
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        // Every response is sent at once in `start`, so there is nothing to stop.
    }

    private func respond(_ task: WKURLSchemeTask, url: URL, status: Int, type: String, body: Data) {
        let headers = [
            "Content-Type": type,
            "Content-Length": "\(body.count)",
            "Cache-Control": "no-cache",
            "Cross-Origin-Opener-Policy": "same-origin",
            "Cross-Origin-Embedder-Policy": "require-corp",
            "Cross-Origin-Resource-Policy": "same-origin",
        ]
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        task.didReceive(response)
        task.didReceive(body)
        task.didFinish()
    }
}
