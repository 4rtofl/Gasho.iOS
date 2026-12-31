// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import Foundation
import UIKit

/// The page's WebSockets (`webSocket` of web/host.mjs), each known by the id the page gave it.
///
/// iOS lets an app run for some 30 s in the background, and then stops its sockets without a word. For most of that time
/// they stay open and the page goes on, to notify of what comes. Then they are closed, and once the app is back the page
/// hears each was cut (1006), and connects again at once.
///
/// URLSession's delegate queue is the main queue, so everything here runs on the main actor.
@MainActor
final class HostSockets: NSObject, URLSessionWebSocketDelegate {
    /// `SocketEvent` of Gasho.GPUI's docs/web-host.md.
    enum Event: Equatable {
        case open
        case text(String)
        case close(code: Int, reason: String)
        case failed(status: Int?, message: String)

        var message: [String: Any] {
            switch self {
            case .open:
                ["type": "open"]
            case let .text(data):
                ["type": "text", "data": data]
            case let .close(code, reason):
                ["type": "close", "code": code, "reason": reason]
            case let .failed(status, message):
                ["type": "failed", "status": status.map { $0 as Any } ?? NSNull(), "message": message]
            }
        }
    }

    /// Cut without a word from the other side.
    private static let cut = Event.close(code: 1006, reason: "")
    /// Of one message. URLSession's own is 1 MiB, less than a long conversation; the desktop app's (tungstenite) is this.
    private static let maxMessageBytes = 64 * 1024 * 1024
    /// How long after its end is known one way (the close, the failed read, the task's end) the others may still come:
    /// the texts before the close, or its code.
    private static let endGrace: TimeInterval = 0.5

    /// Used on the main actor alone; `URLSessionWebSocketTask.receive` wants what its closure holds to be Sendable.
    private final class Socket: @unchecked Sendable {
        let id: Int
        /// Nil for one asked for while the app was in the background.
        let task: URLSessionWebSocketTask?
        var opened = false
        var closed: (code: Int, reason: String)?
        var readEnded = false
        var connecting: Task<Void, Never>?
        var ending: Task<Void, Never>?

        init(_ id: Int, _ task: URLSessionWebSocketTask?) {
            self.id = id
            self.task = task
        }
    }

    var emit: @MainActor (Int, Event) -> Void = { _, _ in }
    /// Told true when the app goes to the background and false when its sockets are closed there, or it is back before:
    /// the page is to go on running in between.
    var keepRunning: @MainActor (Bool) -> Void = { _ in }
    /// From the app's way to the background until its sockets close.
    let backgroundGrace: TimeInterval
    /// How long the app has been in the background; nil when it is not.
    var backgroundMs: Int? {
        backgroundSince.map { Int((ContinuousClock.now - $0) / Duration.milliseconds(1)) }
    }

    private var sockets: [Int: Socket] = [:]
    /// The sockets are closed for the background; the page is told once the app is back.
    private var suspended = false
    private var suspending: Task<Void, Never>?
    private var backgroundSince: ContinuousClock.Instant?
    /// How many texts came since then.
    private var backgroundTexts = 0
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private lazy var session = URLSession(
        configuration: HostHTTP.configuration(),
        delegate: self,
        delegateQueue: .main
    )

    init(backgroundGrace: TimeInterval = 25) {
        self.backgroundGrace = backgroundGrace
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(enteredBackground),
                           name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(entersForeground),
                           name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    func open(_ id: Int, url: URL, headers: [HostHTTP.Header], connectTimeout: TimeInterval) {
        guard !suspended else {
            sockets[id] = Socket(id, nil)
            return
        }
        var request = URLRequest(url: Self.webSocketURL(url))
        // The limit on connecting is below; a WebSocket may be quiet for as long as it likes.
        request.timeoutInterval = 7 * 24 * 60 * 60
        HostHTTP.put(headers, on: &request)
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = Self.maxMessageBytes
        let socket = Socket(id, task)
        sockets[id] = socket
        socket.connecting = after(connectTimeout) { [weak self] in
            self?.end(socket, .failed(status: nil, message: "時間内に接続できませんでした"))
        }
        task.resume()
        receive(socket)
    }

    func send(_ id: Int, _ text: String) {
        // One that cannot be sent ends the socket, which the page hears of.
        sockets[id]?.task?.send(.string(text)) { _ in }
    }

    /// Closed by the page, which hears nothing more of it.
    func close(_ id: Int) {
        guard let socket = sockets.removeValue(forKey: id) else {
            return
        }
        socket.connecting?.cancel()
        socket.ending?.cancel()
        socket.task?.cancel(with: .normalClosure, reason: nil)
    }

    /// For a page that starts again.
    func closeAll() {
        for id in sockets.keys {
            close(id)
        }
    }

    /// The end of a socket, told to the page once.
    private func end(_ socket: Socket, _ event: Event) {
        guard sockets[socket.id] === socket else {
            return
        }
        sockets[socket.id] = nil
        socket.connecting?.cancel()
        socket.ending?.cancel()
        socket.task?.cancel()
        tell(socket.id, event)
    }

    private func tell(_ id: Int, _ event: Event) {
        switch event {
        case .open:
            EventLog.shared.write("host-socket", ["socket": "open"])
        case let .close(code, _):
            EventLog.shared.write("host-socket", ["socket": "close", "code": code])
        case let .failed(status, _):
            EventLog.shared.write("host-socket", ["socket": "failed", "status": status ?? 0])
        case .text:
            break
        }
        emit(id, event)
    }

    private func opened(_ socket: Socket) {
        guard !socket.opened else {
            return
        }
        socket.opened = true
        socket.connecting?.cancel()
        tell(socket.id, .open)
    }

    private func receive(_ socket: Socket) {
        socket.task?.receive { [weak self] result in
            // On the delegate queue, as the delegate's own calls, in their order.
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.received(result, socket) }
            } else {
                DispatchQueue.main.async { self?.received(result, socket) }
            }
        }
    }

    private func received(_ result: Result<URLSessionWebSocketTask.Message, Error>, _ socket: Socket) {
        guard sockets[socket.id] === socket, !suspended else {
            return
        }
        switch result {
        case let .success(message):
            opened(socket)
            // gasho-hub sends only texts.
            if case let .string(text) = message {
                backgroundTexts += 1
                tell(socket.id, .text(text))
            }
            receive(socket)
        case .failure:
            socket.readEnded = true
            endSoon(socket)
        }
    }

    /// Ends an opened socket: at once when both its code and the end of its texts are known, else after the grace. One
    /// that did not open ends with its task, which knows how the server refused it.
    private func endSoon(_ socket: Socket) {
        guard socket.opened else {
            return
        }
        if let closed = socket.closed, socket.readEnded {
            end(socket, .close(code: closed.code, reason: closed.reason))
        } else if socket.ending == nil {
            socket.ending = after(Self.endGrace) { [weak self] in
                self?.end(socket, socket.closed.map { Event.close(code: $0.code, reason: $0.reason) } ?? Self.cut)
            }
        }
    }

    private func find(_ task: URLSessionTask) -> Socket? {
        suspended ? nil : sockets.values.first { $0.task === task }
    }

    private static func webSocketURL(_ url: URL) -> URL {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        switch url.scheme?.lowercased() {
        case "http": parts?.scheme = "ws"
        case "https": parts?.scheme = "wss"
        default: break
        }
        return parts?.url ?? url
    }

    // MARK: The background

    @objc private func enteredBackground() {
        guard !suspended, suspending == nil else {
            return
        }
        backgroundSince = .now
        backgroundTexts = 0
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "gashoHost.sockets") { [weak self] in
            MainActor.assumeIsolated { self?.suspend(expired: true) }
        }
        // Without a task of its own, iOS may stop the app at any moment.
        suspending = after(backgroundTask == .invalid ? 0 : backgroundGrace) { [weak self] in
            self?.suspend(expired: false)
        }
        keepRunning(true)
    }

    /// `expired`: iOS says that the app's time in the background is over, before the grace is. Not private: tests cannot
    /// have iOS say so.
    func suspend(expired: Bool) {
        guard suspending != nil else {
            return
        }
        suspending?.cancel()
        suspending = nil
        suspended = true
        for socket in sockets.values {
            socket.connecting?.cancel()
            socket.ending?.cancel()
            socket.task?.cancel(with: .goingAway, reason: nil)
        }
        EventLog.shared.write("host-sockets-suspended", [
            "sockets": sockets.count,
            "texts": backgroundTexts,
            "backgroundMs": backgroundMs ?? 0,
            "expired": expired,
        ])
        keepRunning(false)
        // Time for the close to go out, before iOS stops the app.
        let ending = backgroundTask
        backgroundTask = .invalid
        _ = after(0.5) {
            UIApplication.shared.endBackgroundTask(ending)
        }
    }

    @objc private func entersForeground() {
        backgroundSince = nil
        if let suspending {
            // Back before they were closed.
            suspending.cancel()
            self.suspending = nil
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
            keepRunning(false)
        }
        guard suspended else {
            return
        }
        suspended = false
        let cut = sockets.values.sorted { $0.id < $1.id }
        sockets = [:]
        for socket in cut {
            tell(socket.id, socket.opened ? Self.cut : .failed(status: nil, message: "アプリが裏に回りました"))
        }
    }

    // MARK: URLSession

    nonisolated func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        MainActor.assumeIsolated {
            guard let socket = find(webSocketTask) else {
                return
            }
            opened(socket)
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        MainActor.assumeIsolated {
            guard let socket = find(webSocketTask) else {
                return
            }
            // CloseCode is an NS_ENUM: it holds codes it has no name for, such as gasho-hub's 4401.
            socket.closed = (closeCode.rawValue, reason.flatMap { String(data: $0, encoding: .utf8) } ?? "")
            endSoon(socket)
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // The cookie stays with the host it was given for: a redirect is a refusal, with its status.
        completionHandler(nil)
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated {
            guard let socket = find(task) else {
                return
            }
            guard socket.opened else {
                let status = (task.response as? HTTPURLResponse)?.statusCode
                let message = status.map { "サーバーが HTTP \($0) で断りました" }
                    ?? error.map { HostHTTP.failure($0).message }
                    ?? "接続できません"
                end(socket, .failed(status: status, message: message))
                return
            }
            endSoon(socket)
        }
    }
}
