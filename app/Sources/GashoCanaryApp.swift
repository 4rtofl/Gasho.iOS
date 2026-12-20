// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

// The prototype's shell (4rtofl/Gasho.iOS#2): one WKWebView over the whole screen, showing the GPUI page the app
// bundles (web/, from web/dist) through the custom scheme gasho://. GPUI draws under the status bar and the home
// indicator and pads its screen by the safe area itself (env(safe-area-inset-*)).

import SwiftUI
import UserNotifications

@main
struct GashoCanaryApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            PageView()
                .ignoresSafeArea()
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Banners show while the app is open too (Adapter.notify posts them with the page in front).
        UNUserNotificationCenter.current().delegate = NotificationPresenter.shared
        EventLog.shared.write("launched", [
            "processStartMs": Launch.processStartMs,
            "bundleVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
        ])
        return true
    }
}

final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationPresenter()

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
