import Foundation

/// Healthy ledgers always stay in place. If the original cannot even be opened, publish a
/// verified sibling by its UUID only. The damaged file and all its sidecars stay together.
struct LedgerLocation: Sendable {
    let primary: URL

    private var directory: URL { primary.deletingLastPathComponent() }
    private var marker: URL { directory.appending(path: "ActiveLedger") }

    func activeFile() async throws -> URL {
        BackupFiles.clearAbandonedCopies()
        let data: Data
        do { data = try Data(contentsOf: marker) } catch CocoaError.fileReadNoSuchFile { return primary }
        guard data.count == 36, let id = UUID(uuidString: String(decoding: data, as: UTF8.self)) else {
            throw LedgerStore.OpenError.unrecognizedDatabase
        }
        let file = recoveredFile(id)
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else {
            // Never let the normal "first launch" path create an empty replacement.
            throw LedgerStore.OpenError.unrecognizedDatabase
        }
        return file
    }

    private func recoveredFile(_ id: UUID) -> URL {
        directory.appending(path: "Recovered/\(id.uuidString)/ledger.sqlite")
    }

    func activateRecovery(write: (URL) throws -> Void) throws {
        let id = UUID()
        let file = recoveredFile(id)
        try BackupFiles.protectedDirectory(at: file.deletingLastPathComponent())
        do {
            try write(file)
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
            _ = try BackupValidation.inspect(file)
            try Task.checkCancellation()
            try Data(id.uuidString.utf8).write(to: marker, options: [.atomic, .completeFileProtection])
        } catch {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            throw error
        }
    }
}
