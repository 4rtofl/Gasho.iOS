// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import UIKit
import UserNotifications

/// The notifications of this device alone (`notify`, `onNotificationOpened` and `setBadge` of web/host.mjs). The app
/// decides when one is due, so they show while it is open too.
@MainActor
final class HostNotifications: NSObject, UNUserNotificationCenterDelegate {
    /// The notification center's delegate from the app's launch on (AppDelegate): a press may be what launches it.
    static let shared = HostNotifications()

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

    /// Asks for permission the first time. One with the id of an earlier one takes its place.
    func post(id: String, title: String, body: String) async throws {
        let center = UNUserNotificationCenter.current()
        guard try await center.requestAuthorization(options: [.alert, .sound, .badge]) else {
            throw HostFailure("通知が許されていません（iPhone の「設定」で許せます）")
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["id": id]
        try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func setBadge(_ count: Int) {
        // Without permission for badges there is none, and nothing to tell the page.
        UNUserNotificationCenter.current().setBadgeCount(max(count, 0), withCompletionHandler: nil)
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
