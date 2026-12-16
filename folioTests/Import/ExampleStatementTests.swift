import Foundation
import GRDB
import Testing

@testable import folio

struct ExampleStatementTests {
    private final class Resources: NSObject {}

    private func contents(_ ledger: LedgerStore) async throws -> [String: [[DatabaseValue]]] {
        try await ledger.queue.read { db in
            let tables = try String.fetchAll(
                db, sql: "SELECT name FROM sqlite_schema WHERE type='table' AND name NOT LIKE 'sqlite_%'")
            return try Dictionary(
                uniqueKeysWithValues: tables.map { name in
                    let rows = try Row.fetchAll(db, sql: "SELECT * FROM \(name.quotedDatabaseIdentifier)")
                    return (name, rows.map { Array($0.databaseValues) })
                })
        }
    }

    @Test func fourFilesSurviveReplayRefundAndReverseOrderUndo() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("ledger.sqlite")
        let store = try await LedgerStore.open(at: url)
        let opening = try #require(CreditCycle.date("2025-01-01"))
        let day = try #require(CreditCycle.date("2025-01-02"))
        _ = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000, date: opening)

        let steps: [(file: String, source: StatementSource, counts: [Int], cash: Int64, spending: Int64)] = [
            ("01-alipay.csv", .alipay, [2, 0, 1, 1, 1], 498_000, 2_000),
            ("02-bank.csv", .bank, [1, 1, 0, 0, 0], 508_000, 2_000),
            ("03-wechat.xlsx", .wechat, [1, 0, 2, 0, 0], 505_150, 4_850),
            ("04-unionpay.csv", .unionPay, [1, 0, 0, 0, 0], 504_000, 6_000),
        ]
        var batches: [String] = []
        var statements: [StatementDocument] = []
        for step in steps {
            let file = try #require(Bundle(for: Resources.self).url(forResource: step.file, withExtension: nil))
            let statement = try await StatementReader.read(file, preferredSource: nil, alias: "")
            #expect(statement.source == step.source)
            let preview = try await store.previewImport(statement)
            let counts = [
                preview.newCount, preview.matchedCount, preview.reviewCount, preview.duplicates, preview.skipped,
            ]
            #expect(counts == step.counts, "\(step.file)")
            batches.append(try await store.commitImport(preview))
            statements.append(statement)
            let snapshot = try await store.snapshot(on: day)
            #expect(snapshot.cashFen == step.cash && snapshot.todayExpenseFen == step.spending)
        }
        try await store.close()

        let reopened = try await LedgerStore.open(at: url)
        for statement in statements {
            #expect(try await reopened.previewImport(statement).importCount == 0)
        }
        let saved = try await reopened.snapshot(on: day)
        #expect(saved.entries.count == 5 && saved.imports.pending.count == 3)
        let coffee = try #require(saved.entries.first { $0.memo == "云朵咖啡" })
        #expect(saved.imports.linked[coffee.id]?.count == 2 && coffee.amountFen == 1_680)
        let lunch = try #require(saved.entries.first { $0.memo == "云朵面馆" })
        let refund = try #require(saved.imports.pending.first { $0.line.amountFen == 850 })
        let before = try await contents(reopened)
        let workspace = try await AgentWorkspace.current(beside: url)
        let agent = try await AgentCoordinator(store: AgentTaskStore.open(workspace))
        let report = try await agent.review(saved)
        #expect(report.findings.count == 3 && report.sharedExpenses.first?.entry.id == coffee.id)
        #expect(report.findings.first { $0.eventID == refund.id }?.transactionID == lunch.id)
        _ = try await AgentCoordinator.simulate(.init(amountFen: 10_000, payment: .cash), in: saved)
        _ = try await agent.review(reopened.snapshot(on: day))
        try agent.store.close()
        #expect(try await contents(reopened) == before)

        try await reopened.resolveImport(refund, as: .refund(expense: lunch.id))
        let credited = try await reopened.snapshot(on: day)
        #expect(credited.cashFen == 504_850 && credited.todayExpenseFen == 5_150)
        #expect(credited.imports.pending.count == 2)

        for batch in batches.reversed() { try await reopened.undoImport(batch) }
        let reset = try await reopened.snapshot(on: day)
        #expect(reset.cashFen == 500_000 && reset.todayExpenseFen == 0)
        #expect(reset.entries.count == 6 && reset.entries.allSatisfy(\.isReversed))
        #expect(reset.imports.pending.isEmpty && reset.imports.linked.isEmpty)
        try await reopened.close()
    }
}
