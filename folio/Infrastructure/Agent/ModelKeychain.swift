import Foundation
import Security

/// The local marker is an opaque installation identifier, never a credential.
/// Reinstalling or restoring the app container must not find a previous user's key.
struct ModelKeychain {
    static let service = "com.thornboo.folio.models.v1"
    let account: UUID

    init(ledger: URL) throws {
        var directory = AgentWorkspace.directory(for: ledger)
        try BackupFiles.protectedDirectory(at: directory)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        let marker = directory.appending(path: "ModelDevice")
        do {
            let value = try String(contentsOf: marker, encoding: .utf8)
            guard let id = UUID(uuidString: value) else { throw RemoteModelError.storage }
            account = id
        } catch CocoaError.fileReadNoSuchFile {
            account = UUID()
            try Data(account.uuidString.utf8).write(
                to: marker, options: [.withoutOverwriting, .completeFileProtection])
        }
    }

    private var match: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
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
        guard status == errSecSuccess, let data = item as? Data else { throw RemoteModelError.storage }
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
            guard SecItemAdd(insert as CFDictionary, nil) == errSecSuccess else { throw RemoteModelError.storage }
        } else if status != errSecSuccess {
            throw RemoteModelError.storage
        }
    }

    func remove() throws {
        let status = SecItemDelete(match as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw RemoteModelError.storage }
    }
}
