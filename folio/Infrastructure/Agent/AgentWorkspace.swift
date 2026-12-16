import Foundation

/// A device-only namespace next to (never inside) the ledger and its backups.
/// Resolve it on the main actor before starting a run, not inside a late callback.
struct AgentWorkspace: Sendable, Equatable {
    let binding: UUID
    let database: URL
    let historical: Set<String>

    private struct Marker: Codable {
        let id: UUID
        let historical: Set<String>
    }

    private static func directory(for ledger: URL) -> URL {
        ledger.deletingLastPathComponent().appending(
            path: ledger.lastPathComponent + ".agent", directoryHint: .isDirectory)
    }

    @MainActor
    static func current(beside ledger: URL, existing: [ImportBatch] = []) throws -> AgentWorkspace {
        var root = directory(for: ledger)
        try BackupFiles.protectedDirectory(at: root)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        let marker = root.appending(path: "Binding")
        let saved: Marker?
        do {
            saved = try JSONDecoder().decode(Marker.self, from: Data(contentsOf: marker))
        } catch CocoaError.fileReadNoSuchFile {
            saved = nil
        }
        let id = saved?.id ?? UUID()
        let baseline = saved?.historical ?? Set(existing.map(\.id))
        if saved?.historical == nil {
            try JSONEncoder().encode(Marker(id: id, historical: baseline))
                .write(to: marker, options: [.atomic, .completeFileProtection])
        }
        return AgentWorkspace(binding: id, database: root.appending(path: "tasks.sqlite"), historical: baseline)
    }

    /// A restore can replace the contents in place, even with an identical copy.
    /// Retire the marker before replacing. A crash can cost progress, never attach
    /// an old job. Moving it aside also handles malformed files or directories.
    @MainActor
    static func invalidate(beside ledger: URL) throws {
        let root = directory(for: ledger)
        let marker = root.appending(path: "Binding")
        let retired = root.appending(path: "Retired-" + UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: marker, to: retired)
        } catch CocoaError.fileNoSuchFile {
            return
        } catch CocoaError.fileReadNoSuchFile {
            return
        }
        if (try? retired.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            try? FileManager.default.removeItem(at: retired)
        }
    }
}
