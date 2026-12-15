import Foundation
import SQLite3
import Testing

@testable import folio

struct ImportRegressionTests {
    private func withLedger(_ body: (LedgerStore, URL, String) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("ledger.sqlite")
        let store = try await LedgerStore.open(at: url)
        let start = try #require(CreditCycle.date("2025-01-01"))
        let bank = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 10_000, date: start)
        try await body(store, url, bank)
        try await store.close()
    }

    private func statement(method: String = "工资卡", another: Bool = false) throws -> StatementDocument {
        var csv = """
            交易时间,交易对方,收/支,金额,收/付款方式,交易状态,交易订单号
            2025-01-02 10:30:00,早安咖啡,支出,16.80,\(method),交易成功,00001234
            """
        if another { csv += "\n2025-01-02 11:30:00,地铁,支出,3.20,\(method),交易成功,00001235" }
        return try StatementReader.decode(Data(csv.utf8), format: "csv", preferredSource: .alipay)
    }

    @discardableResult
    private func sql(_ text: String, at url: URL) throws -> Int64 {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(url.path, &db) == SQLITE_OK)
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        try #require(sqlite3_prepare_v2(db, text, -1, &stmt, nil) == SQLITE_OK)
        let status = sqlite3_step(stmt)
        try #require(status == SQLITE_ROW || status == SQLITE_DONE)
        return status == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : 0
    }

    @Test func interveningManualEntryInvalidatesPreview() async throws {
        try await withLedger { store, _, bank in
            let document = try statement()
            let preview = try await store.previewImport(document)
            try #require(preview.newCount == 1)
            let date = try #require(document.lines.first?.date)
            let id = try await store.record(.init(kind: .expense, amountFen: 1680, accountID: bank), date: date)
            await #expect(throws: ImportError.stale) { _ = try await store.commitImport(preview) }
            let after = try await store.snapshot()
            #expect(after.entries.map(\.id) == [id] && after.cashFen == 8320)
            #expect(after.imports.batches.isEmpty && after.imports.pending.isEmpty)
        }
    }

    @Test func secondEvidenceFailureRollsBackTheEntireBatchAndRequest() async throws {
        try await withLedger { store, url, _ in
            let preview = try await store.previewImport(statement(another: true))
            try #require(preview.newCount == 2)
            try sql(
                """
                CREATE TRIGGER interrupt_import AFTER INSERT ON source_links
                WHEN (SELECT count(*) FROM source_links)=2
                BEGIN SELECT RAISE(ABORT, 'test interruption'); END;
                """, at: url)
            let request = UUID()
            await #expect(throws: (any Error).self) { _ = try await store.commitImport(preview, requestID: request) }
            let failed = try await store.snapshot()
            #expect(failed.entries.isEmpty && failed.cashFen == 10_000)
            for table in ["source_events", "source_links", "batch_events", "import_batches", "categories"] {
                #expect(try sql("SELECT count(*) FROM \(table)", at: url) == 0)
            }
            #expect(try sql("SELECT count(*) FROM transactions WHERE kind<>'opening'", at: url) == 0)
            #expect(try sql("SELECT count(*) FROM operations", at: url) == 1)
            try sql("DROP TRIGGER interrupt_import", at: url)
            let batch = try await store.commitImport(preview, requestID: request)
            let replay = try await store.commitImport(preview, requestID: request)
            let saved = try await store.snapshot()
            #expect(batch == replay && saved.imports.batches.map(\.id) == [batch])
            #expect(saved.entries.count == 2 && saved.cashFen == 8000)
            #expect(try sql("SELECT count(*) FROM source_links WHERE unlinked_by IS NULL", at: url) == 2)
        }
    }

    @Test func racingIndependentRequestsCannotPostTheSamePreviewTwice() async throws {
        try await withLedger { store, url, _ in
            let preview = try await store.previewImport(statement())
            let successes = try await withThrowingTaskGroup(of: Int.self) { group in
                for _ in 0..<2 {
                    group.addTask {
                        do {
                            _ = try await store.commitImport(preview, requestID: UUID())
                            return 1
                        } catch ImportError.stale, ImportError.noChanges { return 0 }
                    }
                }
                var count = 0
                for try await result in group { count += result }
                return count
            }
            let after = try await store.snapshot()
            #expect(successes == 1 && after.imports.batches.count == 1)
            #expect(after.entries.count == 1 && after.cashFen == 8320)
            #expect(try sql("SELECT count(*) FROM source_events", at: url) == 1)
            #expect(try sql("SELECT count(*) FROM source_links", at: url) == 1)
        }
    }

    @Test func issuedHuabeiPrincipalSurvivesBatchUndo() async throws {
        try await withLedger { store, _, bank in
            let start = try #require(CreditCycle.date("2025-01-01"))
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 1, paymentDay: 10, payFromID: bank, date: start)
            let preview = try await store.previewImport(statement(method: "花呗"))
            try #require(preview.newCount == 1)
            let batch = try await store.commitImport(preview)
            let close = try #require(CreditCycle.date("2025-02-01"))
            let due = try #require(CreditCycle.date("2025-02-10"))
            let bill = try await store.closeStatement(accountID: card, closesOn: close, dueOn: due, reportedFen: 1680)
            try await store.undoImport(batch)
            let after = try await store.snapshot()
            let account = try #require(after.creditAccounts.first)
            #expect(after.cashFen == 10_000 && after.creditDebtFen == 1680)
            #expect(account.unbilledFen == 0 && account.billedFen == 1680)
            #expect(account.statements.first?.id == bill && account.statements.first?.remainingFen == 1680)
            #expect(after.entries.count == 1 && after.entries.first?.isReversed == false)
            #expect(after.imports.batches.first?.retained == 1)
        }
    }

    @Test func undoOfMatchedEvidencePreservesTheManualExpense() async throws {
        try await withLedger { store, url, bank in
            let document = try statement()
            let date = try #require(document.lines.first?.date)
            let draft = EntryDraft(kind: .expense, amountFen: 1680, accountID: bank, channel: "支付宝", memo: "早安咖啡")
            let id = try await store.record(draft, date: date)
            let preview = try await store.previewImport(document)
            try #require(preview.reviewCount == 1)
            let batch = try await store.commitImport(preview)
            let pending = try await store.snapshot()
            let event = try #require(pending.imports.pending.first)
            try await store.resolveImport(event, as: .match(id))
            let linked = try await store.snapshot()
            #expect(linked.imports.linked[id]?.first?.createdEntry == false)
            try await store.undoImport(batch)
            let after = try await store.snapshot()
            #expect(after.cashFen == 8320 && after.entries.map(\.id) == [id])
            #expect(after.entries.first?.draft == draft && after.entries.first?.isReversed == false)
            #expect(after.imports.pending.isEmpty && after.imports.linked.isEmpty)
            #expect(try sql("SELECT count(*) FROM source_links WHERE unlinked_by IS NOT NULL", at: url) == 1)
        }
    }
}
