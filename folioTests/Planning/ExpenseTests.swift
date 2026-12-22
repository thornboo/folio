import Foundation
import Testing

@testable import folio

struct ExpenseTests {
    @Test func sharedDinnerMovesCashOnceAndPartialCollectionsAreNotEarnings() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let today = try #require(CreditCycle.date("2025-04-10"))
            let bank = try #require(try await store.snapshot(on: today).accounts.first?.id)
            try await store.addBudget(.init(cycle: .monthly, scope: .init(), limitFen: 100_000), date: today)
            let id = try await store.record(
                .init(kind: .expense, amountFen: 60_000, accountID: bank, category: "餐饮"), date: today)
            let before = try await store.snapshot(on: today)
            let original = try #require(before.entries.first)
            try await store.splitExpense(
                original,
                parts: [
                    .init(kind: .personal, name: "我", amountFen: 15_000, category: BudgetScope.preset("餐饮")),
                    .init(kind: .advance, name: "小林", amountFen: 22_500, dueOn: "2025-04-12"),
                    .init(kind: .advance, name: "小陈", amountFen: 22_500),
                ])
            let split = try await store.snapshot(on: today)
            let purchase = try #require(split.entries.first)
            let claim = try #require(purchase.claims.first)
            #expect(split.cashFen == 440_000 && split.outstandingClaimsFen == 45_000 && split.netFundsFen == 485_000)
            #expect(split.plan.projection?.discretionaryFen == before.plan.projection?.discretionaryFen)
            #expect(split.todayExpenseFen == 15_000)
            #expect(try BudgetReview(snapshot: split).active.first?.spentFen == 15_000)
            await #expect(throws: ExpenseError.linked) { try await store.reverse(transactionID: id, date: today) }
            let request = UUID()
            let payment = try await store.receiveExpense(
                purchase, claim: claim, amountFen: 10_000, accountID: bank, date: today, requestID: request)
            let retry = try await store.receiveExpense(
                purchase, claim: claim, amountFen: 10_000, accountID: bank, date: today, requestID: request)
            #expect(payment == retry)
            await #expect(throws: ExpenseError.stale) {
                try await store.receiveExpense(purchase, claim: claim, amountFen: 10_000, accountID: bank, date: today)
            }
            let partial = try await store.snapshot(on: today)
            #expect(
                partial.cashFen == 450_000 && partial.outstandingClaimsFen == 35_000 && partial.netFundsFen == 485_000)
            #expect(partial.entries.allSatisfy { $0.incomeFen == 0 && !$0.canLinkIncome })
            #expect(partial.plan.projection?.discretionaryFen == 450_000)
            let current = try #require(partial.entries.first { $0.id == id })
            let receipt = try #require(current.claims.first?.recoveries.first)
            await #expect(throws: ExpenseError.hasReceipts) { try await store.clearExpenseSplit(current) }
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
            try await store.undoExpenseRecovery(receipt)
            let restored = try await store.snapshot(on: today)
            #expect(restored.outstandingClaimsFen == 45_000 && restored.cashFen == 440_000)
            #expect(restored.todayExpenseFen == 15_000 && restored.netFundsFen == 485_000)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func reimbursementsReuseExistingDepositsAndAllowAnUnpaidRemainder() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let today = try #require(CreditCycle.date("2025-04-10"))
            let bank = try #require(try await store.snapshot(on: today).accounts.first?.id)
            let id = try await store.record(
                .init(kind: .expense, amountFen: 10_000, accountID: bank, category: "交通"), date: today)
            let original = try #require(try await store.snapshot(on: today).entries.first)
            try await store.splitExpense(original, parts: [.init(kind: .reimbursement, name: "公司", amountFen: 10_000)])
            let batch = try await AgentTestLedger.load(["2025-04-10 16:30:00,公司,收入,70.00,工资卡,成功,EX701"], into: store)
            let paid = try await store.snapshot(on: today)
            let expense = try #require(paid.entries.first { $0.id == id })
            let claim = try #require(expense.claims.first)
            let income = try #require(paid.entries.first { $0.incomeFen == 7000 })
            await #expect(throws: ExpenseError.recheckDeposits) {
                try await store.receiveExpense(expense, claim: claim, amountFen: 7000, accountID: bank, date: today)
            }
            try await store.linkExpenseRecovery(expense, claim: claim, receipt: income)
            let linked = try await store.snapshot(on: today)
            #expect(linked.entries.count == 2 && linked.cashFen == 497_000 && linked.cashFen == paid.cashFen)
            #expect(linked.entries.allSatisfy { $0.incomeFen == 0 } && linked.todayExpenseFen == 0)
            #expect(linked.outstandingClaimsFen == 3000 && linked.netFundsFen == 500_000)
            let purchase = try #require(linked.entries.first { $0.id == id })
            let balance = try #require(purchase.claims.first)
            await #expect(throws: ExpenseError.invalidReceipt) {
                try await store.linkExpenseRecovery(purchase, claim: balance, receipt: income)
            }
            #expect(try await store.retainedImportEntries(batch) == [income.id])
            await #expect(throws: ImportError.stale) { try await store.undoImport(batch, expectedRetained: []) }
            try await store.setClaimAbsorbed(purchase, claim: balance, absorbed: true)
            let writtenOff = try await store.snapshot(on: today)
            #expect(
                writtenOff.todayExpenseFen == 3000 && writtenOff.cashFen == 497_000 && writtenOff.pendingClaims.isEmpty)
            #expect(writtenOff.netFundsFen == 497_000 && writtenOff.plan.projection?.discretionaryFen == 497_000)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
            let closed = try #require(writtenOff.entries.first { $0.id == id })
            let waived = try #require(closed.claims.first)
            try await store.setClaimAbsorbed(closed, claim: waived, absorbed: false)
            let receipt = try #require(waived.recoveries.first)
            try await store.undoExpenseRecovery(receipt)
            let detached = try await store.snapshot(on: today)
            #expect(detached.cashFen == 497_000 && detached.outstandingClaimsFen == 10_000)
            #expect(detached.entries.first { $0.id == income.id }?.incomeFen == 7000)
            let reopened = try #require(detached.entries.first { $0.id == id })
            try await store.clearExpenseSplit(reopened)
            let normal = try await store.snapshot(on: today)
            #expect(normal.todayExpenseFen == 10_000 && normal.pendingClaims.isEmpty)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func mergingKeepsEachDateAndCreditRefundsRespectCollectedShares() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let start = try #require(CreditCycle.date("2025-01-01"))
            let today = try #require(CreditCycle.date("2025-04-10"))
            let bank = try #require(try await store.snapshot(on: today).accounts.first?.id)
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 1, paymentDay: 10, payFromID: bank, date: start)
            try await store.record(
                .init(kind: .expense, amountFen: 2500, accountID: bank, category: "交通"),
                date: today.addingTimeInterval(-86400))
            let id = try await store.record(
                .init(kind: .expense, amountFen: 30_000, accountID: card, category: "餐饮"), date: today)
            let original = try #require(try await store.snapshot(on: today).entries.first { $0.id == id })
            await #expect(throws: ExpenseError.invalidTotal) {
                try await store.splitExpense(original, parts: [.init(kind: .advance, name: "小李", amountFen: 29_999)])
            }
            try await store.splitExpense(
                original,
                parts: [
                    .init(kind: .personal, name: "午餐", amountFen: 10_000, category: BudgetScope.preset("餐饮")),
                    .init(kind: .personal, name: "打车", amountFen: 5000, category: BudgetScope.preset("交通")),
                    .init(kind: .advance, name: "小李", amountFen: 15_000),
                ])
            let before = try await store.snapshot(on: today)
            let group = try await store.mergeExpenses(before.entries, name: "出游")
            let merged = try await store.snapshot(on: today)
            #expect(merged.entries.count == 2 && merged.entries.allSatisfy { $0.mergeID == group })
            #expect(
                merged.todayExpenseFen == 15_000
                    && merged.plan.projection?.discretionaryFen == before.plan.projection?.discretionaryFen)
            let purchase = try #require(merged.entries.first { $0.id == id })
            #expect(purchase.categoryTotals(primary: true) == ["餐饮": 10_000, "交通": 5000])
            let claim = try #require(purchase.claims.first)
            try await store.receiveExpense(purchase, claim: claim, amountFen: 6000, accountID: bank, date: today)
            await #expect(throws: CreditError.invalidRefund) {
                try await store.refund(expenseID: id, amountFen: 24_001, date: today)
            }
            let refund = try await store.refund(expenseID: id, amountFen: 17_000, date: today)
            let after = try await store.snapshot(on: today)
            #expect(after.todayExpenseFen == 0 && after.outstandingClaimsFen == 7000)
            #expect(after.creditDebtFen == 13_000 && after.netFundsFen == 497_500)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
            try await store.reverse(transactionID: refund, date: today)
            try await store.unmergeExpenses(purchase)
            let restored = try await store.snapshot(on: today)
            #expect(restored.entries.allSatisfy { $0.mergeID == nil })
            #expect(restored.todayExpenseFen == 15_000 && restored.outstandingClaimsFen == 9000)
            #expect(restored.netFundsFen == before.netFundsFen)
        }
    }

    @Test func eachRefundKeepsItsShareWhenClaimsAreReopened() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let today = try #require(CreditCycle.date("2025-04-10"))
            let bank = try #require(try await store.snapshot(on: today).accounts.first?.id)
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 1, paymentDay: 10,
                payFromID: bank, date: today.addingTimeInterval(-86400))
            let id = try await store.record(.init(kind: .expense, amountFen: 10_000, accountID: card), date: today)
            func current() async throws -> LedgerEntry {
                let entries = try await store.snapshot(on: today).entries
                return try #require(entries.first { $0.id == id })
            }
            let first = try await store.refund(expenseID: id, amountFen: 1000, date: today)
            try await store.splitExpense(
                try await current(),
                parts: [
                    .init(kind: .advance, name: "甲", amountFen: 5000),
                    .init(kind: .reimbursement, name: "乙", amountFen: 5000),
                ])
            let split = try await current()
            #expect(split.claims.map(\.remainingFen) == [4000, 5000])
            try await store.setClaimAbsorbed(split, claim: split.claims[1], absorbed: true)
            let second = try await store.refund(expenseID: id, amountFen: 3000, date: today)
            let paid = try await current()
            #expect(paid.expenseFen == 2000 && paid.claims[0].remainingFen == 4000)
            try await store.setClaimAbsorbed(paid, claim: paid.claims[1], absorbed: false)
            #expect(try await current().claims.map(\.remainingFen) == [4000, 2000])
            try await store.reverse(transactionID: first, date: today)
            #expect(try await current().claims.map(\.remainingFen) == [5000, 2000])
            try await store.reverse(transactionID: second, date: today)
            #expect(try await current().claims.map(\.remainingFen) == [5000, 5000])
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func historicalReimbursementsAndRetainedImportsKeepTheirProvenance() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let csv = """
                交易时间,商户,收支,金额,支付方式,交易状态,流水号
                2024-12-12 12:00:00,云朵面馆,支出,28.50,工资卡,成功,H01
                2024-12-14 10:00:00,公司,收入,28.50,工资卡,成功,H02
                """
            let file = try StatementReader.decode(Data(csv.utf8), format: "csv", preferredSource: .wechat, alias: "")
            let batch = try await store.commitImport(store.previewImport(file, options: .init(includeHistory: true)))
            let initial = try await store.snapshot()
            let purchase = try #require(initial.entries.first { $0.historical && $0.kind == .expense })
            let receipt = try #require(initial.entries.first { $0.historical && $0.kind == .income })
            try await store.splitExpense(purchase, parts: [.init(kind: .reimbursement, name: "公司", amountFen: 2850)])
            let split = try #require(try await store.snapshot().entries.first { $0.id == purchase.id })
            let claim = try #require(split.claims.first)
            try await store.linkExpenseRecovery(split, claim: claim, receipt: receipt)
            try await store.undoImport(batch, expectedRetained: [purchase.id, receipt.id])
            let after = try await store.snapshot()
            #expect(after.cashFen == 500_000 && after.outstandingClaimsFen == 0)
            #expect(after.entries.count == 2 && after.entries.allSatisfy { $0.expenseFen == 0 && $0.incomeFen == 0 })
            let retained = try #require(after.entries.first { $0.id == purchase.id })
            #expect(retained.createdFromStatement && retained.hasSourceHistory)
            #expect(MerchantAlias.observed(retained, in: after.imports).isEmpty)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }
}
