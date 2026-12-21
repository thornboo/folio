import Foundation
import Security

/// Device-only secrets. Separate services namespace provider profiles and
/// mailbox accounts even if they are used with the same ledger.
struct DeviceKeychainItem<Failure: Error>: Sendable {
    let service: String
    let account: UUID
    let unavailable: Failure

    private var match: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.uuidString,
            kSecAttrSynchronizable as String: false,
        ]
    }

    func read() throws -> Data? {
        var query = match
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw unavailable }
        return data
    }

    /// Replace the whole record in one Keychain operation. A failed edit can
    /// never leave one provider's endpoint paired with another provider's key.
    func write(_ data: Data) throws {
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(match as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            let insert = match.merging(update) { _, new in new }
            guard SecItemAdd(insert as CFDictionary, nil) == errSecSuccess else { throw unavailable }
        } else if status != errSecSuccess {
            throw unavailable
        }
    }

    func remove() throws {
        let status = SecItemDelete(match as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw unavailable }
    }
}
