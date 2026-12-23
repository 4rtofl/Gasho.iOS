// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import Foundation
import WebKit

/// What the web view may show and what goes to the iPhone's own apps.
enum PageLinks {
    /// The app's own page: gasho://app, which SchemeHandler serves from the app's bundle.
    static func isPage(_ url: URL?) -> Bool {
        url?.scheme?.lowercased() == "gasho" && url?.host()?.lowercased() == "app"
    }

    /// A message from the app's own page, not from a frame in it.
    @MainActor
    static func isPage(_ frame: WKFrameInfo) -> Bool {
        frame.isMainFrame && frame.securityOrigin.protocol == "gasho" && frame.securityOrigin.host == "app"
    }

    /// What opens in the iPhone's default browser or mail app. Any other scheme opens nowhere.
    static func opensOutside(_ url: URL?) -> Bool {
        ["http", "https", "mailto"].contains(url?.scheme?.lowercased())
    }
}
