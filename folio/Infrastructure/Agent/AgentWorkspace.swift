import Foundation

/// A device-only namespace next to (never inside) the ledger and its backups.
/// Resolve it on the main actor before starting a run, not inside a late callback.
struct AgentWorkspace: Sendable, Equatable {
    let binding: UUID
    let database: URL

    private static func directory(for ledger: URL) -> URL {
        ledger.deletingLastPathComponent().appending(
            path: ledger.lastPathComponent + ".agent", directoryHint: .isDirectory)
    }

    @MainActor
    static func current(beside ledger: URL) throws -> AgentWorkspace {
        var root = directory(for: ledger)
        try BackupFiles.protectedDirectory(at: root)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        let marker = root.appending(path: "Binding")
        let id: UUID
        do {
            let data = try Data(contentsOf: marker)
            guard data.count == 36, let uuid = UUID(uuidString: String(decoding: data, as: UTF8.self)) else {
                throw AgentFailure.invalidCheckpoint
            }
            id = uuid
        } catch CocoaError.fileReadNoSuchFile {
            id = UUID()
            try Data(id.uuidString.utf8).write(to: marker, options: [.atomic, .completeFileProtection])
        }
        return AgentWorkspace(binding: id, database: root.appending(path: "tasks.sqlite"))
    }

    /// A restore can replace the contents in place, even with an identical copy.
    /// Rotate before replacing. A crash can cost progress, never attach an old job.
    @MainActor
    static func invalidate(beside ledger: URL) throws {
        let root = directory(for: ledger)
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        try Data(UUID().uuidString.utf8).write(
            to: root.appending(path: "Binding"), options: [.atomic, .completeFileProtection])
    }
}
