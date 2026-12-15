import Foundation
import SQLite3
import Testing

@testable import folio

@MainActor
struct BackupSessionTests {
    private let password = UUID().uuidString

    private func withFixture(_ run: (URL, Data) async throws -> Void) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try await LedgerStore.open(at: folder.appending(path: "source.sqlite"))
        try await source.addAccount(name: "备份账户", kind: .wallet, openingFen: 500_000)
        let backup = try await LedgerBackup.export(source, password: password)
        try await source.close()
        try await run(folder.appending(path: "ledger.sqlite"), backup)
    }

    @Test func editsAndScreenLockInvalidateAReviewButOrdinaryRefreshDoesNot() async throws {
        try await withFixture { file, backup in
            let session = LedgerSession(file: file)
            await session.load()
            let before = session.ledgerIdentity
            let stale = try await session.reviewBackup(backup, password: password)
            try await session.save { try await $0.addAccount(name: "工资卡", kind: .bank, openingFen: 150_000) }
            await #expect(throws: BackupError.stale) { try await session.restoreBackup(stale, password: password) }
            let lockReview = try await session.reviewBackup(backup, password: password)
            session.lock()
            await #expect(throws: BackupError.stale) { try await session.restoreBackup(lockReview, password: password) }
            await session.load()
            let recheck = try await session.reviewBackup(backup, password: password)
            await session.load()
            #expect(session.ledgerIdentity == before && !session.saving)
            #expect(try session.recoveryVault.copies().isEmpty)
            try await session.restoreBackup(recheck, password: password)
            guard case .ready(let restored) = session.state else {
                Issue.record("Ledger did not refresh")
                return
            }
            #expect(session.ledgerIdentity != before && !session.saving)
            #expect(restored.cashFen == 500_000 && restored.accounts.first?.name == "备份账户")
            await #expect(throws: BackupError.stale) { try await session.restoreBackup(recheck, password: password) }
            let recovery = try #require(session.recoveryVault.copies().first)
            let original = try await session.reviewBackup(BackupFiles.read(recovery), password: password)
            #expect(original.summary.cashFen == 150_000)
            try await session.restoreBackup(original, password: password)
            guard case .ready(let old) = session.state else {
                Issue.record("Could not undo restore")
                return
            }
            #expect(old.cashFen == 150_000 && old.accounts.first?.name == "工资卡")
            session.lock()
        }
    }

    @Test func unreadableLedgerIsKeptInPlaceAndRepairedLedgerSurvivesRelaunch() async throws {
        try await withFixture { file, backup in
            let original = Data(repeating: 0xBA, count: 4096)
            try original.write(to: file)
            let session = LedgerSession(file: file)
            await session.load()
            guard case .unavailable = session.state else {
                Issue.record("Opened an invalid file")
                return
            }
            try #require(session.canRecover)
            let location = LedgerLocation(primary: file)
            let review = try await session.reviewBackup(backup, password: password)
            #expect(review.recovering)
            #expect(try await location.activeFile() == file)
            await #expect(throws: BackupCipher.Failure.authentication) {
                try await session.restoreBackup(review, password: UUID().uuidString)
            }
            #expect(try await location.activeFile() == file)
            let confirmed = try await session.reviewBackup(backup, password: password)
            try await session.restoreBackup(confirmed, password: password)
            guard case .ready(let data) = session.state else {
                Issue.record("Failed to recover")
                return
            }
            #expect(!session.canRecover && data.cashFen == 500_000)
            let alternate = try await location.activeFile()
            #expect(alternate != file)
            try await session.save { try await $0.addAccount(name: "现金", kind: .cash, openingFen: 88) }
            session.lock()
            let next = LedgerSession(file: file)
            await next.load()
            guard case .ready(let recovered) = next.state else {
                Issue.record("Failed to reopen")
                return
            }
            #expect(recovered.cashFen == 500_088)
            #expect(try Data(contentsOf: file) == original)
            next.lock()
        }
    }

    @Test func interruptedEmergencyRecoveryNeverPublishesAnIncompleteFile() async throws {
        try await withFixture { file, _ in
            let location = LedgerLocation(primary: file)
            let original = Data([0, 1, 2, 3])
            try original.write(to: file)
            #expect(throws: (any Error).self) {
                try location.activateRecovery { newFile in try Data([0]).write(to: newFile) }
            }
            #expect(try await location.activeFile() == file)
            #expect(try Data(contentsOf: file) == original)
            let marker = file.deletingLastPathComponent().appending(path: "ActiveLedger")
            for invalid in ["../../unexpected", UUID().uuidString] {
                try Data(invalid.utf8).write(to: marker)
                await #expect(throws: LedgerStore.OpenError.self) { try await location.activeFile() }
            }
        }
    }

    @Test func newerLedgerIsNeverOfferedEmergencyReplacement() async throws {
        try await withFixture { file, backup in
            var handle: OpaquePointer?
            try #require(sqlite3_open(file.path, &handle) == SQLITE_OK)
            try #require(sqlite3_exec(handle, "PRAGMA user_version=999", nil, nil, nil) == SQLITE_OK)
            sqlite3_close(handle)
            let session = LedgerSession(file: file)
            await session.load()
            #expect(!session.canRecover)
            await #expect(throws: BackupError.stale) { try await session.reviewBackup(backup, password: password) }
        }
    }
}
