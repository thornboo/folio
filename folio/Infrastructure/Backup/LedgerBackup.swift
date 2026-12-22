import Foundation
import GRDB

struct BackupSummary: Sendable, Equatable {
    let createdAt: Date
    let version: Int
    let accountCount: Int
    let entryCount: Int
    let importCount: Int
    let wishCount: Int
    let savingsCount: Int
    let savingsFen: Int64
    let cashFen: Int64?
    let debtFen: Int64?
    let cardCreditFen: Int64?

    init(createdAt: Date, version: Int, snapshot: LedgerSnapshot) {
        self.createdAt = createdAt
        self.version = version
        accountCount = snapshot.accounts.count + snapshot.creditAccounts.count
        entryCount = snapshot.entries.count
        importCount = snapshot.imports.batches.count + snapshot.legacyBatches.count
        wishCount = snapshot.wishes.count
        savingsCount = snapshot.savings.goals.count
        savingsFen = snapshot.savings.totalFen
        cashFen = snapshot.cashFen
        debtFen = snapshot.creditDebtFen
        cardCreditFen = snapshot.cardCreditFen
    }
}

enum LedgerBackup {
    /// v1 plaintext is a big-endian UInt64 Unix time followed by the standalone SQLite image.
    static func export(_ store: LedgerStore, password: String, now: Date = Date()) async throws -> Data {
        try BackupCipher.validatePassword(password)
        return try await BackupFiles.withStagingFile { url in
            try copyToFile(store.queue, url: url)
            _ = try BackupValidation.inspect(url)
            let copy = try await LedgerStore.open(at: url)
            do {
                _ = try await checkedSnapshot(copy)
                try await copy.close()
            } catch {
                try? await copy.close()
                throw error
            }
            try Task.checkCancellation()
            let seconds = now.timeIntervalSince1970
            guard seconds >= 0, seconds < 253_402_300_800 else { throw BackupError.invalid }
            var payload = withUnsafeBytes(of: UInt64(seconds).bigEndian) { Data($0) }
            payload.append(try Data(contentsOf: url, options: .mappedIfSafe))
            let encrypted = try BackupCipher.seal(payload, password: password)
            try Task.checkCancellation()
            return encrypted
        }
    }

    static func preview(_ file: Data, password: String) async throws -> BackupSummary {
        try await withValidatedLedger(file, password: password) { _, summary in summary }
    }

    /// Called with exclusive write access from LedgerSession. The safety copy must be durable
    /// before SQLite starts its own transaction on the live queue.
    static func restore(
        _ file: Data, password: String, to store: LedgerStore, recovery: RecoveryVault,
        progress: (@Sendable () throws -> Void)? = nil
    ) async throws {
        try await withValidatedLedger(file, password: password) { source, _ in
            let previous: [URL]
            let saved: URL
            do {
                previous = try recovery.copies()
                let original = try await export(store, password: password)
                saved = try recovery.save(original)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw BackupError.recoveryCopy
            }
            do {
                try Task.checkCancellation()
                try source.queue.backup(to: store.queue, pagesPerStep: 32) { step in
                    if !step.isCompleted {
                        try Task.checkCancellation()
                        try progress?()
                    }
                }
            } catch {
                try? recovery.remove(saved)
                throw BackupError.interrupted
            }
            // SQLITE_DONE has committed. Cleanup or refresh failures must not invite a second restore.
            for old in previous { try? recovery.remove(old) }
        }
    }

    /// Used only when there is no readable destination to preserve with an online backup.
    static func recover(_ file: Data, password: String, at location: LedgerLocation) async throws {
        try await withValidatedLedger(file, password: password) { source, _ in
            try location.activateRecovery { url in
                try copyToFile(source.queue, url: url)
            }
        }
    }

    private static func copyToFile(_ source: DatabaseQueue, url: URL) throws {
        try source.read { db in
            guard let pages = try Int.fetchOne(db, sql: "PRAGMA page_count"),
                let size = try Int.fetchOne(db, sql: "PRAGMA page_size"),
                size > 0, pages <= BackupFiles.maximumDatabaseBytes / size
            else { throw BackupError.tooLarge }
        }
        let destination = try DatabaseQueue(path: url.path)
        do {
            try source.backup(to: destination, pagesPerStep: 128) { _ in try Task.checkCancellation() }
            // A WAL source can leave WAL mode in the copied header. Make the image independently
            // readable without the source's shared-memory or journal sidecars.
            try destination.writeWithoutTransaction { db in
                guard try String.fetchOne(db, sql: "PRAGMA journal_mode=DELETE") == "delete" else {
                    throw BackupError.unavailable
                }
            }
            try destination.close()
        } catch {
            try? destination.close()
            throw error
        }
    }

    private static func checkedSnapshot(_ store: LedgerStore) async throws -> LedgerSnapshot {
        let snapshot = try await store.snapshot()
        let accountIDs = snapshot.accounts.map(\.id) + snapshot.creditAccounts.map(\.id)
        let savingsEventIDs = snapshot.savings.goals.flatMap { $0.events.map(\.id) }
        guard Set(accountIDs).count == accountIDs.count,
            Set(snapshot.wishes.map(\.id)).count == snapshot.wishes.count,
            Set(snapshot.savings.goals.map(\.id)).count == snapshot.savings.goals.count,
            Set(savingsEventIDs).count == savingsEventIDs.count,
            snapshot.plan.savingsFen == snapshot.savings.totalFen,
            Set(snapshot.entries.map(\.id)).count == snapshot.entries.count
        else { throw BackupError.invalid }
        return snapshot
    }

    private static func unpack(_ file: Data, password: String, at url: URL) throws -> Date {
        let payload = try BackupCipher.open(file, password: password)
        let image = payload.dropFirst(8)
        guard image.count <= BackupFiles.maximumDatabaseBytes else { throw BackupError.tooLarge }
        guard image.starts(with: "SQLite format 3\0".utf8) else { throw BackupError.invalid }
        let seconds = payload.prefix(8).reduce(UInt64.zero) { ($0 << 8) | UInt64($1) }
        guard seconds < 253_402_300_800 else { throw BackupError.invalid }
        try Task.checkCancellation()
        try image.write(to: url, options: [.withoutOverwriting, .completeFileProtection])
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    /// Re-open the same in-memory ciphertext on confirmation. No unencrypted file survives
    /// a preview, and changing the original document in Files cannot change what gets restored.
    private static func withValidatedLedger<T: Sendable>(
        _ file: Data, password: String, perform: (LedgerStore, BackupSummary) async throws -> T
    ) async throws -> T {
        try await BackupFiles.withStagingFile { url in
            let created = try unpack(file, password: password, at: url)
            let version: Int
            let staged: LedgerStore
            do {
                version = try BackupValidation.inspect(url)
                staged = try await LedgerStore.open(at: url)
            } catch let error as BackupError { throw error } catch { throw BackupError.invalid }

            do {
                let snapshot: LedgerSnapshot
                do { snapshot = try await checkedSnapshot(staged) } catch { throw BackupError.invalid }
                try Task.checkCancellation()
                let summary = BackupSummary(createdAt: created, version: version, snapshot: snapshot)
                let value = try await perform(staged, summary)
                try? await staged.close()
                return value
            } catch {
                try? await staged.close()
                throw error
            }
        }
    }
}
