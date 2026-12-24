// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import Foundation
import Network

/// The page's HTTP requests (`http` of web/host.mjs), over a URLSession that keeps nothing: each request goes out with
/// the headers it was given, its cookie among them, and what a server sets is only told to the page.
///
/// URLSession's delegate queue is the main queue, so everything here runs on the main actor.
@MainActor
final class HostHTTP: NSObject, URLSessionDataDelegate {
    typealias Header = (name: String, value: String)
    typealias Completion = @MainActor (Result<Response, HostFailure>) -> Void

    struct Request {
        var method = "GET"
        var url: URL
        var headers: [Header] = []
        var body: Data?
        /// Whether to follow redirects, up to `maxRedirects`, or give the first answer as it is.
        var follow = true
        var connectTimeout: TimeInterval = 10
        /// Until the whole body is there; nil for no limit.
        var timeout: TimeInterval?
        /// How long the connection may be quiet; nil for no limit but `timeout`.
        var idleTimeout: TimeInterval?
        var maxBytes: Int
    }

    struct Response {
        let status: Int
        /// The names in lower case, each `Set-Cookie` an element of its own.
        let headers: [Header]
        let body: Data
    }

    private static let maxRedirects = 10
    /// No limit, for URLSession: its own default for a whole transfer.
    private static let forever: TimeInterval = 7 * 24 * 60 * 60

    /// A request under way, from `send` until its completion is called.
    private final class Exchange {
        let request: Request
        let completion: Completion
        var task: URLSessionTask?
        var response: HTTPURLResponse?
        var body = Data()
        var redirects = 0
        /// A redirect led where the cookie may not go (`keepsCredentials`): it does not go out again, even if another
        /// leads back.
        var lostCredentials = false
        var deadline: Task<Void, Never>?
        var connecting: ConnectWatch?

        init(_ request: Request, _ completion: @escaping Completion) {
            self.request = request
            self.completion = completion
        }
    }

    private var exchanges: [Int: Exchange] = [:]
    private lazy var session = URLSession(
        configuration: Self.configuration(),
        delegate: self,
        delegateQueue: .main
    )

    /// No cookies, cache or credentials but those a request brings (HostSockets uses it too).
    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        return configuration
    }

    func send(_ request: Request, completion: @escaping Completion) {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        // URLSession's own limit is how long the connection may be quiet, from the start on.
        urlRequest.timeoutInterval = request.idleTimeout ?? Self.forever
        Self.put(request.headers, on: &urlRequest)

        let exchange = Exchange(request, completion)
        let task = session.dataTask(with: urlRequest)
        let id = task.taskIdentifier
        exchange.task = task
        exchanges[id] = exchange
        if let timeout = request.timeout {
            exchange.deadline = after(timeout) { [weak self] in
                self?.finish(id, .failure(HostFailure("時間内に答えが返りませんでした")))
            }
        }
        watchConnection(id, to: request.url)
        task.resume()
    }

    /// Ends every request, for a page that starts again.
    func cancelAll() {
        for id in exchanges.keys {
            finish(id, .failure(HostFailure("ページが読み込み直されました")))
        }
    }

    /// Calls the request's completion, once.
    private func finish(_ id: Int, _ result: Result<Response, HostFailure>) {
        guard let exchange = exchanges.removeValue(forKey: id) else {
            return
        }
        exchange.deadline?.cancel()
        exchange.connecting?.stop()
        exchange.task?.cancel()
        exchange.completion(result)
    }

    private func watchConnection(_ id: Int, to url: URL) {
        guard let exchange = exchanges[id] else {
            return
        }
        exchange.connecting?.stop()
        exchange.connecting = ConnectWatch(url, timeout: exchange.request.connectTimeout) { [weak self] in
            self?.finish(id, .failure(HostFailure("時間内に接続できませんでした")))
        }
    }

    // MARK: URLSession

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        MainActor.assumeIsolated {
            let id = task.taskIdentifier
            guard let exchange = exchanges[id], exchange.request.follow else {
                // The redirect is then the answer.
                completionHandler(nil)
                return
            }
            guard exchange.redirects < Self.maxRedirects, let url = request.url else {
                completionHandler(nil)
                finish(id, .failure(HostFailure("リダイレクトが多すぎます")))
                return
            }
            exchange.redirects += 1
            if !Self.keepsCredentials(from: response.url, to: url) {
                exchange.lostCredentials = true
            }
            var next = request
            next.httpShouldHandleCookies = false
            for name in ["Cookie", "Authorization"] {
                next.setValue(nil, forHTTPHeaderField: name)
            }
            if !exchange.lostCredentials {
                let kept = exchange.request.headers.filter { ["cookie", "authorization"].contains($0.name.lowercased()) }
                Self.put(kept, on: &next)
            }
            watchConnection(id, to: url)
            completionHandler(next)
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        // It is connected.
        MainActor.assumeIsolated {
            exchanges[task.taskIdentifier]?.connecting?.stop()
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        MainActor.assumeIsolated {
            guard let exchange = exchanges[dataTask.taskIdentifier] else {
                completionHandler(.cancel)
                return
            }
            exchange.connecting?.stop()
            exchange.response = response as? HTTPURLResponse
            completionHandler(.allow)
        }
    }

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        MainActor.assumeIsolated {
            let id = dataTask.taskIdentifier
            guard let exchange = exchanges[id] else {
                return
            }
            guard exchange.body.count + data.count <= exchange.request.maxBytes else {
                finish(id, .failure(HostFailure("応答が大きすぎます（上限は \(exchange.request.maxBytes) バイト）")))
                return
            }
            exchange.body.append(data)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated {
            let id = task.taskIdentifier
            guard let exchange = exchanges[id] else {
                return
            }
            if let error {
                finish(id, .failure(Self.failure(error)))
            } else if let response = exchange.response {
                finish(id, .success(Response(
                    status: response.statusCode,
                    headers: Self.headers(of: response),
                    body: exchange.body
                )))
            } else {
                finish(id, .failure(HostFailure("HTTP の応答ではありません")))
            }
        }
    }

    // MARK: What crosses to the page

    /// The system's words for the error, which name neither the URL nor the headers.
    static func failure(_ error: Error) -> HostFailure {
        HostFailure("接続できません：\(error.localizedDescription)")
    }

    /// Whether the cookie and the authorization go along with a redirect: only to the same host name, and not from https
    /// to http, which would send the device's token in the clear.
    static func keepsCredentials(from: URL?, to: URL) -> Bool {
        guard let host = from?.host()?.lowercased(), host == to.host()?.lowercased() else {
            return false
        }
        return from?.scheme?.lowercased() != "https" || to.scheme?.lowercased() == "https"
    }

    static func put(_ headers: [Header], on request: inout URLRequest) {
        request.httpShouldHandleCookies = false
        for (name, value) in headers {
            // URLRequest puts a second value after a comma, which does not part cookies.
            if name.lowercased() == "cookie", let before = request.value(forHTTPHeaderField: name) {
                request.setValue("\(before); \(value)", forHTTPHeaderField: name)
            } else {
                request.addValue(value, forHTTPHeaderField: name)
            }
        }
    }

    private static func headers(of response: HTTPURLResponse) -> [Header] {
        var headers: [Header] = []
        for (key, value) in response.allHeaderFields {
            guard let name = (key as? String)?.lowercased(), let value = value as? String else {
                continue
            }
            if name == "set-cookie" {
                headers += splitSetCookie(value).map { (name: name, value: $0) }
            } else {
                headers.append((name: name, value: value))
            }
        }
        if response.value(forHTTPHeaderField: "Content-Encoding") != nil {
            // URLSession has undone it: neither is true of the body the page gets.
            headers.removeAll { ["content-encoding", "content-length"].contains($0.name) }
        }
        return headers.sorted { $0.name < $1.name }
    }

    /// The `Set-Cookie` headers of a response, which HTTPURLResponse joins with commas, as they were sent. A comma
    /// parts two only when `name=` follows: the one in `Expires=Wed, 21 Oct 2037 …` does not. HTTPCookie would part
    /// them too, but drops those not for the URL's host and gives their values without the text.
    static func splitSetCookie(_ joined: String) -> [String] {
        joined.split(separator: #/,\s*(?=[^=;,\s]+=)/#).map(String.init)
    }

    static func url(_ value: Any?) -> URL? {
        guard let text = value as? String, let url = URL(string: text), url.host() != nil,
              ["http", "https", "ws", "wss"].contains(url.scheme?.lowercased())
        else {
            return nil
        }
        return url
    }

    static func headers(_ value: Any?) -> [Header] {
        (value as? [[String]] ?? []).filter { $0.count == 2 }.map { (name: $0[0], value: $0[1]) }
    }

    /// Milliseconds from the page; nil for none.
    static func seconds(_ value: Any?) -> TimeInterval? {
        (value as? NSNumber).map { $0.doubleValue / 1000 }
    }
}

extension HostHTTP.Request {
    /// `HttpRequest` of Gasho.GPUI's docs/web-host.md, with its body in base64.
    @MainActor
    init?(_ message: [String: Any]) {
        guard let url = HostHTTP.url(message["url"]), let method = message["method"] as? String,
              let maxBytes = message["maxBytes"] as? NSNumber
        else {
            return nil
        }
        self.init(url: url, maxBytes: Int(min(maxBytes.doubleValue, Double(Int32.max))))
        self.method = method
        headers = HostHTTP.headers(message["headers"])
        if let base64 = message["body"] as? String {
            guard let data = Data(base64Encoded: base64) else {
                return nil
            }
            body = data
        }
        follow = message["redirects"] as? String != "manual"
        connectTimeout = HostHTTP.seconds(message["connectTimeoutMs"]) ?? connectTimeout
        timeout = HostHTTP.seconds(message["timeoutMs"])
    }
}

/// Whether a connection to a URL's host is made in time. URLSession does not say when it has connected, only when the
/// answer's headers come, so a host that is not there looks like one slow to answer. Without a word from the server for
/// a moment, this connects to it too (TCP only, sending nothing): `timedOut` is called when that has not worked by the
/// time limit either. Most requests are answered, and `stop` called, before that second connection.
@MainActor
final class ConnectWatch {
    private var tasks: [Task<Void, Never>] = []
    private var probe: NWConnection?

    init(_ url: URL, timeout: TimeInterval, timedOut: @escaping @MainActor () -> Void) {
        tasks.append(after(min(1, timeout / 2)) { [weak self] in
            self?.connect(url)
        })
        tasks.append(after(timeout) { [weak self] in
            guard let self else {
                return
            }
            let connected = probe?.state == .ready
            stop()
            if !connected {
                timedOut()
            }
        })
    }

    private func connect(_ url: URL) {
        guard let host = url.host() else {
            return
        }
        let port = url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
        let probe = NWConnection(
            host: NWEndpoint.Host(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))),
            port: NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? .http,
            using: .tcp
        )
        probe.start(queue: .main)
        self.probe = probe
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        probe?.cancel()
        probe = nil
    }
}
