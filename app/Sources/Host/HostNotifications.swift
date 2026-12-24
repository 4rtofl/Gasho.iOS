// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import UIKit
import UserNotifications

/// The notifications of this device alone (`allowNotifications`, `notify`, `onNotificationOpened` and `setBadge` of
/// web/host.mjs). The app decides when one is due, so they show while it is open too.
@MainActor
final class HostNotifications: NSObject, UNUserNotificationCenterDelegate {
    /// The notification center's delegate from the app's launch on (AppDelegate): a press may be what launches it.
    static let shared = HostNotifications()

    /// What is asked of iOS. Tests give their own: they cannot answer its question to the person.
    struct System {
        /// Asks the person the first time; from then on, what they answered or set since.
        var ask: @MainActor () async throws -> Bool = {
            try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        }
        var add: @MainActor (UNNotificationRequest) async throws -> Void = {
            try await UNUserNotificationCenter.current().add($0)
        }
        var setBadge: @MainActor (Int) -> Void = {
            // Without permission for badges there is none, and nothing to tell the page.
            UNUserNotificationCenter.current().setBadgeCount($0, withCompletionHandler: nil)
        }
    }

    private static let refused = HostFailure("通知が許されていません（iPhone の「設定」で許せます）")

    var system = System()
    /// The last one the page gave.
    private var badge: Int?
    private var listener: (@MainActor (String) -> Void)?
    /// Pressed while no page listened: before the app started, or while its page was loaded again.
    private var waiting: [String] = []

    /// Has `listener` hear the id of each notification pressed from now on, and first those pressed before.
    func listen(_ listener: @escaping @MainActor (String) -> Void) {
        self.listener = listener
        let pressed = waiting
        waiting = []
        for id in pressed {
            listener(id)
        }
    }

    func stopListening() {
        listener = nil
    }

    func pressed(_ id: String) {
        EventLog.shared.write("host-notification-opened", ["heard": listener != nil])
        if let listener {
            listener(id)
        } else {
            waiting.append(id)
        }
    }

    /// Asks for permission the first time, and throws without it. A badge given before it did not show: it does now.
    func allow() async throws {
        guard try await system.ask() else {
            throw Self.refused
        }
        if let badge {
            system.setBadge(badge)
        }
    }

    /// Why `allow` or `post` threw, for the page.
    static func reason(_ error: Error) -> String {
        // iOS tells of a refusal in two ways: with its answer, or with this error.
        if (error as? UNError)?.code == .notificationsNotAllowed {
            return refused.message
        }
        return (error as? HostFailure)?.message ?? "通知を出せません：\(error.localizedDescription)"
    }

    /// One with the id of an earlier one takes its place.
    func post(id: String, title: String, body: String) async throws {
        try await allow()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["id": id]
        try await system.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func setBadge(_ count: Int) {
        let count = max(count, 0)
        badge = count
        system.setBadge(count)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let id = response.actionIdentifier == UNNotificationDefaultActionIdentifier
            ? response.notification.request.content.userInfo["id"] as? String
            : nil
        Task { @MainActor in
            if let id {
                self.pressed(id)
            }
            completionHandler()
        }
    }
}
