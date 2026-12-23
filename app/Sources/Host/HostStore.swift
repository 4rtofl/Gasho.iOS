// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import Foundation
import Security

/// The app's settings (`config` and `saveConfig` of web/host.mjs), one JSON text. It holds the device's token, so it is
/// in the Keychain: readable after the first unlock, on this device only, and in no backup of another device.
struct HostStore {
    var service = "org.Artofl.gasho.canary.host"
    private let account = "config"

    init() {}

    init(service: String) {
        self.service = service
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    /// The text saved last; nil when none is. Throws when there may be one that cannot be read.
    func read() throws -> String? {
        var item = query
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data, let json = String(data: data, encoding: .utf8) else {
            throw HostFailure("Keychain から設定を読めません：OSStatus \(status)")
        }
        return json
    }

    /// In place of the text there, which stays when this fails.
    func write(_ json: String) throws {
        let values: [String: Any] = [
            kSecValueData as String: Data(json.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw HostFailure("Keychain に設定を保存できません：OSStatus \(status)")
        }
    }

    func remove() {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ] as CFDictionary)
    }

    /// What the prototype's screen kept before it went through `gashoHost` (until build 251).
    static func removePrototypes() {
        HostStore(service: "org.Artofl.gasho.canary.poc").remove()
    }
}
