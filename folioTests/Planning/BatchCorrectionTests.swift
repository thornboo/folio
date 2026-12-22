import Foundation
import Testing

@testable import folio

struct BatchCorrectionTests {
    @Test func importedAnnotationsRestoreLocksEvidenceAndMissingRowsWithoutMovingMoney() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let batch = try await AgentTestLedger.load([AgentTestLedger.lunch], into: store)
            let first = try await store.snapshot()
            let purchase = try #require(first.entries.first)
            let cash = try #require(first.accounts.first)
            let manual = try await store.record(
                .init(kind: .expense, amountFen: 1200, accountID: cash.id, memo: "原始备注", category: "交通"))
            let wallet = try await store.addAccount(name: "零钱", kind: .wallet, openingFen: 8000)
            let project = try await store.addProject(name: "旅行")
            let before = try await store.snapshot()
            let ids: Set<String> = [manual, purchase.id]
            #expect(throws: BatchCorrectionError.account) {
                try BatchCorrection(accountID: wallet).preview(in: before, entryIDs: [purchase.id])
            }
            let category = try #require(BatchCorrection.categories(in: before).first { $0.path == "餐饮" })
            let plan = try BatchCorrection(categoryID: category.id, projectID: project, merchant: "云朵面馆")
                .preview(in: before, entryIDs: ids)
            let id = try await store.applyBatchCorrection(plan)
            #expect(try await store.applyBatchCorrection(plan) == id)
            let mismatch = try BatchCorrection(merchant: "另一家店").preview(in: before, entryIDs: ids, requestID: plan.id)
            await #expect(throws: LedgerError.mismatchedRetry) { try await store.applyBatchCorrection(mismatch) }
            let edited = try await store.snapshot()
            #expect(edited.cashFen == before.cashFen && edited.entries.count == before.entries.count)
            #expect(edited.batchCorrections.count == 1)
            #expect(
                edited.entries.allSatisfy {
                    $0.category == "餐饮" && $0.classification?.locked == true && $0.classification?.projectID == project
                })
            #expect(edited.entries.first { $0.id == manual }?.canonicalMerchant == "云朵面馆")
            #expect(edited.entries.first { $0.id == manual }?.memo == "原始备注")
            #expect(
                edited.imports.linked[purchase.id]?.first?.linkID == before.imports.linked[purchase.id]?.first?.linkID)
            #expect(try await store.retainedImportEntries(batch).contains(purchase.id))
            let undo = UUID()
            for _ in 0..<2 { try await store.undoBatchCorrection(id, requestID: undo) }
            let restored = try await store.snapshot()
            #expect(restored.entries.map(\.classification) == before.entries.map(\.classification))
            #expect(restored.entries.map(\.canonicalMerchant) == before.entries.map(\.canonicalMerchant))
            #expect(restored.cashFen == before.cashFen && restored.batchCorrections.first?.undone == true)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func accountCorrectionRepostsAtOriginalTimeAndStaleUndoDoesNotTouchAnyRow() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let day = try #require(CreditCycle.date("2025-01-10"))
            let bank = try #require(try await store.snapshot().accounts.first?.id)
            let wallet = try await store.addAccount(name: "零钱", kind: .wallet, openingFen: 8000, date: day)
            for amount: Int64 in [1000, 1200] {
                try await store.record(
                    .init(kind: .expense, amountFen: amount, accountID: bank, category: "购物"), date: day)
            }
            let before = try await store.snapshot()
            let ids = Set(before.entries.map(\.id))
            let move = try BatchCorrection(accountID: wallet).preview(in: before, entryIDs: ids)
            let batch = try await store.applyBatchCorrection(move)
            let edited = try await store.snapshot()
            let active = edited.entries.filter { !$0.isReversed }
            #expect(edited.cashFen == before.cashFen && active.count == 2)
            #expect(edited.accounts.first { $0.id == wallet }?.balanceFen == 5800)
            #expect(active.allSatisfy { $0.draft.accountID == wallet && $0.occurredAt == day && $0.category == "购物" })
            try await store.undoBatchCorrection(batch)
            let restored = try await store.snapshot()
            #expect(restored.accounts.map(\.balanceFen) == before.accounts.map(\.balanceFen))
            let current = restored.entries.filter { !$0.isReversed }
            #expect(current.count == 2 && current.allSatisfy { $0.draft.accountID == bank })
            let fix = try BatchCorrection(merchant: "文具店").preview(in: restored, entryIDs: Set(current.map(\.id)))
            let second = try await store.applyBatchCorrection(fix)
            let last = try #require(current.last)
            try await store.addProject(name: "学习用品", assigningTo: last.id)
            await #expect(throws: BatchCorrectionError.stale) { try await store.undoBatchCorrection(second) }
            let unchanged = try await store.snapshot()
            #expect(unchanged.entries.filter { !$0.isReversed }.allSatisfy { $0.canonicalMerchant == "文具店" })
            #expect(unchanged.batchCorrections.first?.undone == false)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }
}
