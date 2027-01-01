// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

#if targetEnvironment(simulator)

import WebKit

/// Has the simulator's WebKit wait for its GPU process for as long as that takes (4rtofl/Gasho.iOS#47).
///
/// WebKit gives the GPU process 15 s for each answer (`WebProcess::gpuProcessTimeoutDuration`), and then the page loses
/// its WebGL context. On CI's Macs the simulator's first shaders take about that long, 5 to 15 s and more, so the app
/// stopped there on some runs and not on others. An iPhone takes no such time and keeps the 15 s: none of this is in
/// the app that goes to TestFlight.
///
/// The switch is WebKit's own, for stopping its processes in a debugger. It is no public API, and no setting from
/// outside the app reaches a WKWebView, hence the calls by name.
@MainActor
enum SimulatorWebKit {
    private static let key = "ChildProcessDebuggabilityEnabled"
    private static let setter = NSSelectorFromString("_setEnabled:forFeature:")
    private static let getter = NSSelectorFromString("_isEnabledForFeature:")

    private static var feature: NSObject? {
        let list = NSSelectorFromString("_features")
        guard WKPreferences.responds(to: list),
              let features = (WKPreferences.self as AnyObject).perform(list)?.takeUnretainedValue() as? [NSObject]
        else {
            return nil
        }
        return features.first { $0.value(forKey: "key") as? String == key }
    }

    static func waitForTheGPU(_ preferences: WKPreferences) {
        guard let feature, preferences.responds(to: setter), let method = preferences.method(for: setter) else {
            return
        }
        typealias Setter = @convention(c) (NSObject, Selector, Bool, NSObject) -> Void
        unsafeBitCast(method, to: Setter.self)(preferences, setter, true, feature)
    }

    /// Whether it does; nil when this WebKit has no such switch (HostPageTests).
    static func waitsForTheGPU(_ preferences: WKPreferences) -> Bool? {
        guard let feature, preferences.responds(to: getter), let method = preferences.method(for: getter) else {
            return nil
        }
        typealias Getter = @convention(c) (NSObject, Selector, NSObject) -> Bool
        return unsafeBitCast(method, to: Getter.self)(preferences, getter, feature)
    }
}

#endif
