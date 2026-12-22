import Foundation
import Testing

@testable import folio

struct LegacyMigrationTests {
    private final class Resources: NSObject {}

    private func sample(_ name: String, _ provider: LegacyProvider) async throws -> LegacyExport {
        let url = try #require(Bundle(for: Resources.self).url(forResource: name, withExtension: "csv"))
        return try await LegacyReader.read(url, provider: provider)
    }

    private func file(_ text: String, _ provider: LegacyProvider = .iCost) throws -> LegacyExport {
        try LegacyReader.decode(Data(text.utf8), format: "csv", provider: provider)
    }

    @Test func historyRestoresStatisticsWithoutMovingOpeningMoneyTwice() async throws {
        let document = try await sample("08-icost", .iCost)
        let other = try await sample("09-shark", .shark)
        try await AgentTestLedger.withLedger { store, url in
            let start = try #require(CreditCycle.date("2025-01-01"))
            let wallet = try await store.addAccount(name: "零钱", kind: .wallet, openingFen: 10000, date: start)
            let base = try await store.snapshot()
            var options = LegacyOptions()
            options.booksAsProjects = true
            options.includeNotes = false
            options.historyOnly = true
            let history = try LegacyPlanner.preview(document, options: options, snapshot: base)
            #expect(history.totals.added == 3 && history.totals.skipped == 3)
            #expect(history.totals.cashAfterFen == 510000)
            options.historyOnly = false
            let plan = try LegacyPlanner.preview(document, options: options, snapshot: base)
            #expect(plan.canSave && plan.totals.added == 6 && plan.totals.historical == 3)
            #expect(plan.totals.expenseFen == 3850 && plan.totals.incomeFen == 502000)
            #expect(plan.totals.transferFen == 88000 && plan.totals.cashAfterFen == 511000)
            let batch = try await store.commitLegacy(plan)
            #expect(try await store.commitLegacy(plan) == batch)
            let result = try await store.snapshot()
            #expect(result.accounts.first { $0.id == wallet }?.balanceFen == 18000)
            #expect(result.cashFen == 511000 && result.legacyBatches.first?.totals == plan.totals)
            #expect(result.entries.map(\.expenseFen).reduce(0, +) == 3850)
            #expect(result.entries.map(\.incomeFen).reduce(0, +) == 502000)
            let meal = try #require(result.entries.first { $0.amountFen == 2850 })
            #expect(meal.category == "餐饮 / 午餐" && meal.classification?.projectID != nil)
            #expect(meal.memo == nil && meal.legacyOrigins.first?.memo == nil)
            #expect(meal.legacyOrigins.first?.tags == ["聚餐", "同事"])
            #expect(meal.matchesLedgerSearch("ICOST") && meal.matchesLedgerSearch("家庭"))
            #expect(meal.matchesLedgerSearch("同事") && !meal.matchesLedgerSearch("午餐备注"))
            #expect(result.imports.pending.isEmpty && result.imports.linked.isEmpty)
            let again = try LegacyPlanner.preview(document, snapshot: result)
            #expect(again.totals.duplicates == 6 && !again.canSave)
            var shark = LegacyOptions()
            shark.accounts[""] = meal.draft.accountID
            let overlap = try LegacyPlanner.preview(other, options: shark, snapshot: result)
            #expect(overlap.totals.pending == 2 && overlap.totals.skipped == 1)
            for item in overlap.items where item.needsReview {
                shark.choices[item.id] = .link(try #require(item.candidates.first))
            }
            let second = try LegacyPlanner.preview(other, options: shark, snapshot: result)
            #expect(second.totals.matched == 2 && second.totals.expenseFen == 3500)
            let separate = try await store.commitLegacy(second)
            let both = try await store.snapshot()
            #expect(both.cashFen == 507500 && both.entries.map(\.expenseFen).reduce(0, +) == 7350)
            #expect(try await store.retainedImportEntries(batch).count == 2)
            try await store.undoImport(separate, expectedRetained: [])
            #expect(try await store.snapshot().cashFen == 511000)
            #expect(try await store.retainedImportEntries(batch).isEmpty)
            try await store.undoImport(batch, expectedRetained: [])
            let restored = try await store.snapshot()
            #expect(restored.cashFen == base.cashFen && restored.entries.allSatisfy(\.isReversed))
            #expect(restored.legacyBatches.count == 2 && restored.legacyBatches.allSatisfy(\.undone))
            #expect(try LegacyPlanner.preview(document, snapshot: restored).totals.added == 6)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func openingInstantProtectsCardDebtAndBothSidesOfTransfers() async throws {
        let document = try file(
            """
            日期,类型,金额,一级分类,账户1,账户2
            2025-01-02 12:00:00,支出,50,餐饮,花呗,
            2025-01-02 12:00:01,支出,10,餐饮,花呗,
            2025-01-02,支出,20,交通,零钱,
            2025-01-02 09:00:00,转账,80,,工资卡,零钱
            """)
        try await AgentTestLedger.withLedger { store, _ in
            let cutoff = try #require(document.rows.first?.date)
            _ = try await store.addAccount(name: "零钱", kind: .wallet, openingFen: 10000, date: cutoff, basis: .current)
            try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 1, paymentDay: 10,
                openingDebtFen: 5000, date: cutoff, basis: .current)
            let snapshot = try await store.snapshot(on: cutoff)
            let pending = try LegacyPlanner.preview(document, snapshot: snapshot)
            #expect(pending.totals.pending == 2 && !pending.canSave)
            await #expect(throws: LegacyMigrationError.unresolved) { try await store.commitLegacy(pending) }
            var options = LegacyOptions()
            options.times[4] = cutoff
            options.choices[5] = .skip
            let preview = try LegacyPlanner.preview(document, options: options, snapshot: snapshot)
            #expect(preview.totals.historical == 2 && preview.totals.added == 3)
            let id = try await store.commitLegacy(preview)
            let current = try await store.snapshot(on: cutoff)
            #expect(current.creditDebtFen == 6000 && current.todayExpenseFen == 8000)
            #expect(current.cashFen == snapshot.cashFen)
            try await store.undoImport(id)
            let undone = try await store.snapshot(on: cutoff)
            #expect(undone.creditDebtFen == 5000 && undone.todayExpenseFen == 0)
        }
    }

    @Test func sharkMatchesExistingPaymentsAndRefusesAStalePreview() async throws {
        let shark = try file(
            """
            日期,收支类型,类别,金额,备注
            2025年1月2日,支出,餐饮,28.50,午餐
            """, .shark)
        try await AgentTestLedger.withLedger { store, url in
            let base = try await store.snapshot()
            let account = try #require(base.accounts.first?.id)
            #expect(try LegacyPlanner.preview(shark, snapshot: base).totals.pending == 1)
            var options = LegacyOptions()
            options.accounts[""] = account
            let stale = try LegacyPlanner.preview(shark, options: options, snapshot: base)
            try await AgentTestLedger.load([AgentTestLedger.lunch], into: store)
            await #expect(throws: LegacyMigrationError.stale) { try await store.commitLegacy(stale) }
            let paid = try await store.snapshot()
            let candidate = try LegacyPlanner.preview(shark, options: options, snapshot: paid)
            let target = try #require(candidate.items.first?.candidates.first)
            #expect(!candidate.canSave && paid.legacyBatches.isEmpty)
            options.choices[2] = .link(target)
            let plan = try LegacyPlanner.preview(shark, options: options, snapshot: paid)
            #expect(plan.totals.matched == 1 && plan.totals.expenseFen == 0)
            let batch = try await store.commitLegacy(plan)
            let linked = try await store.snapshot()
            #expect(linked.entries.count == 1 && linked.cashFen == 497150)
            #expect(linked.entries.first?.legacyOrigins.first?.created == false)
            try await store.undoImport(batch)
            let restored = try await store.snapshot()
            #expect(restored.cashFen == paid.cashFen && restored.entries.first?.legacyOrigins.isEmpty == true)
            #expect(restored.imports.linked[target]?.count == 1)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func identicalRowsNeedReviewWhenFundingChangesOrOnlyLocalNumbersDiffer() async throws {
        let shark = try file(
            """
            日期,收支类型,类别,金额,备注
            2025-01-02,支出,餐饮,18,早餐
            """, .shark)
        let numbered = try file(
            """
            日期,类型,金额,一级分类,账户1,商户,账单ID
            2025-01-03 09:04:00,支出,18,餐饮,工资卡,云朵面馆,A100
            2025-01-03 09:04:00,支出,18,餐饮,工资卡,云朵面馆,A101
            2025-01-03 09:04:00,支出,18,餐饮,工资卡,云朵面馆,A100
            2025-01-03 09:04:00,支出,21,餐饮,工资卡,云朵面馆,A100
            """)
        try await AgentTestLedger.withLedger { store, _ in
            let start = try #require(CreditCycle.date("2025-01-01"))
            let wallet = try await store.addAccount(name: "零钱", kind: .wallet, openingFen: 5000, date: start)
            let base = try await store.snapshot()
            let bank = try #require(base.accounts.first { $0.name == "工资卡" }?.id)
            let review = try LegacyPlanner.preview(numbered, snapshot: base)
            #expect(review.totals.added == 1 && review.totals.pending == 2 && review.totals.duplicates == 1)
            var options = LegacyOptions()
            options.accounts[""] = bank
            try await store.commitLegacy(LegacyPlanner.preview(shark, options: options, snapshot: base))
            let first = try await store.snapshot()
            #expect(try LegacyPlanner.preview(shark, options: options, snapshot: first).totals.duplicates == 1)
            options.sourceOverrides[2] = wallet
            #expect(try LegacyPlanner.preview(shark, options: options, snapshot: first).totals.pending == 1)
            options.choices[2] = .separate
            try await store.commitLegacy(LegacyPlanner.preview(shark, options: options, snapshot: first))
            let both = try await store.snapshot()
            #expect(both.cashFen == 501400 && both.entries.count == 2)
            #expect(try LegacyPlanner.preview(shark, options: options, snapshot: both).totals.duplicates == 1)
            options.sourceOverrides.removeAll()
            #expect(try LegacyPlanner.preview(shark, options: options, snapshot: both).totals.duplicates == 1)
        }
    }

    @Test func delayedBankSettlementIsReviewedInEitherOrder() async throws {
        let old = try file(
            """
            日期,类型,金额,一级分类,账户1,商户
            2025-01-02,支出,28.50,餐饮,工资卡,云朵面馆
            """)
        let text = "交易时间,商户,收支,金额,支付方式,交易状态,流水号\n2025-01-03 09:00:00,支付宝-云朵面馆,支出,28.50,工资卡,成功,B012"
        let bank = try StatementReader.decode(Data(text.utf8), format: "csv", preferredSource: .bank)
        try await AgentTestLedger.withLedger { store, _ in
            let base = try await store.snapshot()
            let batch = try await store.commitLegacy(LegacyPlanner.preview(old, snapshot: base))
            let after = try await store.previewImport(bank)
            #expect(after.items.first?.decision == .review(.candidate))
            try await store.undoImport(batch)
            try await store.commitImport(store.previewImport(bank))
            let paid = try await store.snapshot()
            let reverse = try LegacyPlanner.preview(old, snapshot: paid)
            #expect(reverse.totals.pending == 1 && reverse.items.first?.candidates.count == 1)
        }
    }

    @Test func laterStatementAndOtherLedgersCannotSilentlyDuplicateAnEntry() async throws {
        let old = try file(
            """
            日期,类型,金额,一级分类,账户1,备注
            2025-01-02,支出,28.50,餐饮,工资卡,午餐
            """)
        let shark = try file(
            """
            日期,收支类型,类别,账户,金额,备注
            2025-01-02,支出,餐饮,工资卡,28.50,早饭
            """, .shark)
        try await AgentTestLedger.withLedger { store, url in
            let plan = try LegacyPlanner.preview(old, snapshot: await store.snapshot())
            let id = try await store.commitLegacy(plan)
            let result = try await store.snapshot()
            let target = try #require(result.entries.first?.id)
            #expect(try LegacyPlanner.preview(shark, snapshot: result).totals.pending == 1)
            let statement = "交易时间,商户,收支,金额,支付方式,交易状态,流水号\n" + AgentTestLedger.lunch
            let file = try StatementReader.decode(
                Data(statement.utf8), format: "csv", preferredSource: .wechat, alias: "")
            let next = try await store.previewImport(file)
            #expect(next.items.first?.decision == .review(.candidate))
            try await store.commitImport(next)
            let pending = try await store.snapshot()
            let event = try #require(pending.imports.pending.first)
            try await store.resolveImport(event, as: .match(target))
            #expect(try await store.retainedImportEntries(id) == [target])
            try await store.undoImport(id, expectedRetained: [target])
            let final = try await store.snapshot()
            #expect(final.cashFen == 497150 && final.entries.filter { !$0.isReversed }.count == 1)
            #expect(final.legacyBatches.first?.retained == 1 && final.imports.linked[target]?.count == 1)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }
}
