// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

// Gasho Canary for iPhone: one WKWebView over the whole screen, showing Gasho.GPUI's app in the page the app bundles
// (web/, from web/dist) through the custom scheme gasho://. GPUI draws under the status bar and the home
// indicator and pads its screen by the safe area itself (env(safe-area-inset-*)).

import SwiftUI
import UserNotifications

@main
struct GashoCanaryApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            // Under XCTest (app/Tests), the tests open pages of their own.
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                PageView()
                    .ignoresSafeArea()
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Before this returns: a pressed notification may be what launches the app.
        UNUserNotificationCenter.current().delegate = HostNotifications.shared
        HostStore.removePrototypes()
        let info = { (key: String) in Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "" }
        EventLog.shared.write("launched", [
            "processStartMs": Launch.processStartMs,
            "bundleVersion": info("CFBundleVersion"),
        ])
        RunLog.shared.write(.info, from: "shell", """
            Gasho Canary \(info("CFBundleShortVersionString")) (\(info("CFBundleVersion"))) started, \
            iOS \(UIDevice.current.systemVersion)
            """)
        return true
    }
}
