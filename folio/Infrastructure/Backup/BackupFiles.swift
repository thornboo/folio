import Foundation

enum BackupError: LocalizedError, Equatable {
    case unreadable, tooLarge, invalid, newerLedger, unavailable, stale, recoveryCopy, interrupted

    var errorDescription: String? {
        switch self {
        case .unreadable: "无法读取备份，请确认文件已下载并可访问。"
        case .tooLarge: "当前支持的账本大小上限为 128 MB。"
        case .invalid: "账本结构或数据校验未通过，无法恢复。"
        case .newerLedger: "这份备份来自更新版本的 folio，请升级后再恢复。"
        case .unavailable: "暂时无法处理备份，请检查设备是否已解锁、存储空间是否充足。"
        case .stale: "当前账本已变化，请重新校验备份。"
        case .recoveryCopy: "未能保存原账本的加密副本，已停止恢复。请检查可用空间。"
        case .interrupted: "恢复未完成，原账本已保留。请重试。"
        }
    }
}

enum BackupFiles {
    static let maximumDatabaseBytes = 128 * 1024 * 1024
    static let fileExtension = "foliobackup"

    /// The picker may point to a file provider. Bound the actual read, even if the declared size changes.
    static func read(_ url: URL) async throws -> Data {
        guard url.isFileURL else { throw BackupError.unreadable }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var error: NSError?
        var result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { file in
            result = Result {
                let properties = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard properties.isRegularFile == true else { throw BackupError.unreadable }
                let limit = BackupCipher.maxFileBytes
                guard (properties.fileSize ?? 0) <= limit else { throw BackupError.tooLarge }
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                var data = Data()
                while let block = try handle.read(upToCount: 256 * 1024), !block.isEmpty {
                    try Task.checkCancellation()
                    guard block.count <= limit - data.count else { throw BackupError.tooLarge }
                    data.append(block)
                }
                return data
            }
        }
        guard error == nil, let result else { throw BackupError.unreadable }
        do { return try result.get() } catch let error as BackupError { throw error } catch {
            try Task.checkCancellation()
            throw BackupError.unreadable
        }
    }

    private static let stagingRoot = URL.temporaryDirectory.appending(
        path: "folio-backup-staging", directoryHint: .isDirectory)

    // Run once per process. Only our own temporary directories can be left by an interrupted copy.
    private static let cleanup: Void = {
        let files = FileManager.default
        for folder in (try? files.contentsOfDirectory(at: stagingRoot, includingPropertiesForKeys: nil)) ?? []
        where UUID(uuidString: folder.lastPathComponent) != nil {
            try? files.removeItem(at: folder)
        }
    }()

    static func clearAbandonedCopies() { _ = cleanup }

    static func protectedDirectory(at directory: URL) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
    }

    static func withStagingFile<T: Sendable>(_ body: (URL) async throws -> T) async throws -> T {
        clearAbandonedCopies()
        let folder = stagingRoot.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try protectedDirectory(at: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Task.checkCancellation()
        return try await body(folder.appending(path: "ledger.sqlite"))
    }
}

/// Keep the old encrypted copy until the new ledger transaction commits. If the process dies
/// between those two operations, both valid copies remain visible in the recovery list.
struct RecoveryVault: Sendable {
    private let directory: URL

    init(ledgerFile: URL) {
        directory = ledgerFile.deletingLastPathComponent().appending(path: "Recovery", directoryHint: .isDirectory)
    }

    func copies() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles]
        ).filter {
            $0.pathExtension == BackupFiles.fileExtension
                && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil
        }.sorted { lhs, rhs in
            try lhs.resourceValues(forKeys: [.creationDateKey]).creationDate ?? .distantPast
                > rhs.resourceValues(forKeys: [.creationDateKey]).creationDate ?? .distantPast
        }
    }

    func save(_ encrypted: Data) throws -> URL {
        var folder = directory
        try BackupFiles.protectedDirectory(at: folder)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let file = folder.appending(path: UUID().uuidString).appendingPathExtension(BackupFiles.fileExtension)
        try encrypted.write(to: file, options: [.atomic, .completeFileProtection])
        return file
    }

    func remove(_ copy: URL) throws {
        guard try copies().contains(copy) else { throw BackupError.stale }
        try FileManager.default.removeItem(at: copy)
    }
}
