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

    static func directory(for ledger: URL) -> URL {
        ledger.deletingLastPathComponent().appending(
            path: ledger.lastPathComponent + ".agent", directoryHint: .isDirectory)
    }

    /// A background intent must never establish the first-import baseline
    /// or create a workspace after restoration invalidated the old binding.
    @MainActor
    static func existing(beside ledger: URL) throws -> AgentWorkspace? {
        try existing(in: directory(for: ledger))
    }

    @MainActor
    func isCurrent() throws -> Bool {
        try Self.existing(in: database.deletingLastPathComponent())?.binding == binding
    }

    private static func existing(in root: URL) throws -> AgentWorkspace? {
        do {
            let data = try Data(contentsOf: root.appending(path: "Binding"))
            let marker = try JSONDecoder().decode(Marker.self, from: data)
            return AgentWorkspace(
                binding: marker.id, database: root.appending(path: "tasks.sqlite"), historical: marker.historical)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    @MainActor
    static func current(beside ledger: URL, existing: [ImportBatch] = []) throws -> AgentWorkspace {
        var root = directory(for: ledger)
        try BackupFiles.protectedDirectory(at: root)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        let marker = root.appending(path: "Binding")
        if let saved = try Self.existing(beside: ledger) { return saved }
        // Also covers an interrupted restore after retiring the previous marker.
        PaymentNoticeJournal.discard(in: root)
        ManualEntryDraft.discard(in: root)
        let id = UUID()
        let baseline = Set(existing.map(\.id))
        try JSONEncoder().encode(Marker(id: id, historical: baseline))
            .write(to: marker, options: [.atomic, .completeFileProtection])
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
        } catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {}
        // Recovery can run before there is a usable in-memory workspace.
        PaymentNoticeJournal.discard(in: root)
        ManualEntryDraft.discard(in: root)
        if (try? retired.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            try? FileManager.default.removeItem(at: retired)
        }
    }
}
