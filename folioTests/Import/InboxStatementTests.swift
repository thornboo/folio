import Foundation
import Testing

@testable import folio

@MainActor
struct InboxStatementTests {
    private final class Resources: NSObject {}

    private func limits(_ f: RulesFixture) throws -> ReceiptLimits {
        let bank = try #require(f.data.accounts.first { $0.name == "工资卡" })
        return ReceiptLimits(accounts: [bank.id], singleFen: 3000, totalFen: 4000)
    }

    @Test func onlyNewExpensesWithinBothLimitsSpendTheGrant() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try f.setTime("2025-01-08 12:00:00")
        let first = f.bill("SAFE-1", "30")
        let csv = try await f.preview([
            first, first, f.bill("LARGE", "30.01"), f.bill("OTHER", "1", account: "备用卡"),
            "2025-01-07 12:00:00,奖金,收入,100,工资卡,成功,INCOME",
            "2025-01-07 12:00:00,小店,收入,10,工资卡,退款成功,RETURN",
            "2025-01-07 12:00:00,信用卡还款,支出,5,工资卡,成功,REPAY",
            f.bill("CONFLICT", "2"), f.bill("CONFLICT", "3"), f.bill("OVER", "10.01"), f.bill("SAFE-2", "10"),
        ])
        let before = try f.data
        let plan = try await f.ledger.prepareInboxStatement(csv.document, limits: limits(f))
        #expect(
            plan.preview.items.map(\.decision) == [
                .post, .duplicate, .review(.imageLimit), .review(.imageAccount), .review(.manual),
                .review(.refund), .review(.repayment), .review(.conflict), .review(.conflict),
                .review(.imageLimit), .post,
            ])
        #expect(plan.preview.expenseFen == 4000 && plan.preview.incomeFen == 0)
        #expect(try f.data.revision == before.revision)
        try await f.ledger.commitInboxStatement(plan)
        let after = try f.data
        #expect(after.cashFen == before.cashFen.map { $0 - 4000 })
        #expect(after.imports.pending.count == 8 && after.entries.count == before.entries.count + 2)
        await #expect(throws: ImportError.stale) { try await f.ledger.commitInboxStatement(plan) }
    }

    @Test func workbookReplayAndUndoCannotAuthorizeAnOldExpenseAgain() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let file = try #require(Bundle(for: Resources.self).url(forResource: "03-wechat.xlsx", withExtension: nil))
        let book = try await StatementReader.read(file, preferredSource: nil, alias: "")
        let policy = try limits(f)
        let before = try f.data
        let plan = try await f.ledger.prepareInboxStatement(book, limits: policy)
        #expect(plan.preview.expenseFen == 2850 && plan.preview.reviewCount == 2)
        try await f.ledger.commitInboxStatement(plan)
        let batch = try #require(f.data.imports.batches.first { $0.id == plan.id.uuidString })
        #expect(!batch.fromImages && batch.added == 1 && batch.pending == 2)
        let repeated = try await f.ledger.prepareInboxStatement(book, limits: policy)
        #expect(repeated.preview.importCount == 0 && repeated.preview.duplicates == 3)
        await #expect(throws: ImportError.noChanges) { try await f.ledger.commitInboxStatement(repeated) }
        try await f.ledger.save { try await $0.undoImport(batch.id) }
        let again = try await f.ledger.prepareInboxStatement(book, limits: policy)
        #expect(again.preview.newCount == 0 && again.preview.reviewCount == 3)
        #expect(try f.data.cashFen == before.cashFen)
    }

    @Test func permissionExpiresAndUserRulesRemainIndependentOfFileUndo() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.activate()
        let policy = try limits(f)
        let csv = try await f.preview([f.bill("AUTO-1", "23.50")])
        let expired = try await f.ledger.prepareInboxStatement(csv.document, limits: policy)
        try f.setTime("2025-01-08 12:05:00")
        await #expect(throws: ImportError.stale) { try await f.ledger.commitInboxStatement(expired) }
        #expect(try await f.ledger.ruleBook().versions.first?.usedFen == 0)
        let plan = try await f.ledger.prepareInboxStatement(csv.document, limits: policy)
        #expect(plan.preview.automaticCount == 1)
        try await f.ledger.commitInboxStatement(plan)
        let after = try f.data
        let entry = try #require(after.entries.first { $0.amountFen == 2350 })
        #expect(entry.classification?.categoryID == "tea")
        let protected = try await f.ledger.retainedImportEntries(plan.id.uuidString, revision: after.revision)
        #expect(protected == [entry.id])
        let bank = try await f.preview([f.bill("BANK-1", "23.50")], source: .bank)
        #expect(bank.matchedCount == 1)
        let review = try await f.ledger.prepareInboxStatement(bank.document, limits: policy)
        #expect(review.preview.items.first?.decision == .review(.candidate))
        try await f.ledger.commitInboxStatement(review)
        #expect(try f.data.cashFen == after.cashFen)
        #expect(try await f.ledger.ruleBook().versions.first?.usedFen == 2350)
    }
}
