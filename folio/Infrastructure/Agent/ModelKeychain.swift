import Foundation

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

    private var item: DeviceKeychainItem<RemoteModelError> {
        DeviceKeychainItem(service: Self.service, account: account, unavailable: .storage)
    }

    func read() throws -> Data? { try item.read() }
    func write(_ data: Data) throws { try item.write(data) }
    func remove() throws { try item.remove() }
}
