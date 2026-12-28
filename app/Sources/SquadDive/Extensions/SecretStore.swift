import Foundation
import Security

/// Small secrets in the login Keychain, one service per kind. With `SQUADDIVE_KEYCHAIN=memory` (tests, demos) nothing is kept.
final class SecretStore: @unchecked Sendable {
    private let service: String
    private let lock = NSLock()
    private var kept: [String: Data]?

    init(_ kind: String) {
        service = "\(Brand.keychainService).\(kind)"
        if Brand.keychainService == "memory" { kept = [:] }
    }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    func read(_ account: String) -> Data? {
        if let k = lock.withLock({ kept }) { return k[account] }
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    func write(_ data: Data, _ account: String, label: String) {
        if lock.withLock({ kept?[account] = data; return kept != nil }) { return }
        var add = query(account)
        SecItemDelete(add as CFDictionary)
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "\(Brand.appName) — \(label)"
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    func delete(_ account: String) {
        if lock.withLock({ kept?[account] = nil; return kept != nil }) { return }
        SecItemDelete(query(account) as CFDictionary)
    }
}
