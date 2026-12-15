import Foundation
import SQLite3
import Testing

@testable import folio

struct LedgerMigrationTests {
    private func withFile(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder.appendingPathComponent("test.sqlite"))
    }

    /// Check the actual disk file independently of GRDB's open connection.
    private func run(_ sql: String, in file: URL) throws -> Int64 {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        try #require(sqlite3_open(file.path, &handle) == SQLITE_OK)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        try #require(sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK)
        let result = sqlite3_step(statement)
        try #require(result == SQLITE_ROW || result == SQLITE_DONE)
        return result == SQLITE_ROW ? sqlite3_column_int64(statement, 0) : 0
    }

    @Test func openingTwiceMigratesOnceAndPreservesRows() async throws {
        try await withFile { file in
            let store = try await LedgerStore.open(at: file)
            try await store.close()
            #expect(try run("PRAGMA user_version", in: file) == 1)
            #expect(try run("SELECT count(*) FROM accounts", in: file) == 0)
            _ = try run("INSERT INTO accounts(id,name,kind) VALUES ('a','A','wallet')", in: file)
            let next = try await LedgerStore.open(at: file)
            try await next.close()
            #expect(try run("SELECT count(*) FROM accounts WHERE id='a'", in: file) == 1)
            #expect(try run("SELECT count(*) FROM grdb_migrations", in: file) == 1)
            #expect(try run("SELECT count(*) FROM pragma_foreign_key_check", in: file) == 0)
        }
    }

    @Test func refusesToOverwriteUnrelatedOrNewerFiles() async throws {
        try await withFile { file in
            _ = try run("CREATE TABLE original (value INTEGER)", in: file)
            _ = try run("INSERT INTO original VALUES (42)", in: file)
            await #expect(throws: LedgerStore.OpenError.self) { try await LedgerStore.open(at: file) }
            #expect(try run("SELECT value FROM original", in: file) == 42)
            #expect(try run("SELECT count(*) FROM sqlite_schema WHERE name='accounts'", in: file) == 0)
        }
        try await withFile { file in
            let store = try await LedgerStore.open(at: file)
            try await store.close()
            _ = try run("INSERT INTO grdb_migrations VALUES ('future')", in: file)
            await #expect(throws: LedgerStore.OpenError.self) { try await LedgerStore.open(at: file) }
            #expect(try run("SELECT count(*) FROM grdb_migrations", in: file) == 2)
        }
    }

    @Test func reversalUsesTheOriginalBusinessDayAndActualUndoTime() async throws {
        try await withFile { file in
            let store = try await LedgerStore.open(at: file)
            let earlier = Date().addingTimeInterval(-3 * 86_400)
            let bank = try await store.addAccount(name: "Bank", kind: .bank, openingFen: 2_000, date: earlier)
            let id = try await store.record(.init(kind: .expense, amountFen: 500, accountID: bank), date: earlier)
            try await store.reverse(transactionID: id)
            try await store.close()
            let matches = try run(
                """
                SELECT count(*) FROM transactions r JOIN transactions t ON t.id = r.related_id
                WHERE r.kind='reversal' AND r.business_day=t.business_day AND r.occurred_at>t.occurred_at
                """, in: file)
            #expect(matches == 1)
        }
    }

    @Test func missingPostingGuardKeepsExistingLedgerClosed() async throws {
        try await withFile { file in
            let store = try await LedgerStore.open(at: file)
            try await store.addAccount(name: "Bank", kind: .bank, openingFen: 10_000)
            try await store.close()
            _ = try run("DROP TRIGGER validate_journal", in: file)
            await #expect(throws: LedgerStore.OpenError.self) { try await LedgerStore.open(at: file) }
            #expect(try run("SELECT cash_minor FROM v_available_cash", in: file) == 10_000)
        }
    }

    @Test func corruptFileIsNotReplacedWithAnEmptyLedger() async throws {
        try await withFile { file in
            let bytes = Data(repeating: 0x53, count: 1024)
            try bytes.write(to: file)
            await #expect(throws: (any Error).self) { try await LedgerStore.open(at: file) }
            #expect(try Data(contentsOf: file) == bytes)
        }
    }
}
