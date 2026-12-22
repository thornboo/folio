import Foundation
import Testing

@testable import folio

struct LedgerMonthFlowTests {
    private func day(_ date: String) throws -> Date { try #require(CreditCycle.date(date)) }

    @Test func openingThroughMonthEndKeepsCashDebtAndNextPaydaySeparate() async throws {
        // The fixture opens an empty store and adds a ¥5,000 bank account on January 1.
        try await AgentTestLedger.withLedger { store, _ in
            let start = try day("2025-01-01")
            let end = try day("2025-01-31")
            let initial = try await store.snapshot(on: start)
            let bank = try #require(initial.accounts.first?.id)
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 31, paymentDay: 10, payFromID: bank,
                openingDebtFen: 12_000, date: start)
            let csv = """
                日期,类型,金额,一级分类,账户1,商户
                2024-12-28,支出,120,购物,花呗,书店
                2024-12-31,收入,5000,工资,工资卡,示例公司
                2025-01-02 12:32:00,支出,28.50,餐饮,工资卡,云朵面馆
                """
            let history = try LegacyReader.decode(Data(csv.utf8), format: "csv", provider: .iCost)
            let plan = try LegacyPlanner.preview(history, snapshot: await store.snapshot(on: start))
            #expect(plan.totals.historical == 2 && plan.totals.added == 3)
            try await store.commitLegacy(plan)
            let opened = try await store.snapshot(on: day("2025-01-02"))
            #expect(opened.cashFen == 497_150 && opened.creditDebtFen == 12_000 && opened.todayExpenseFen == 2_850)
            #expect(try LegacyPlanner.preview(history, snapshot: opened).totals.duplicates == 3)
            let lunch = try #require(opened.entries.first { $0.amountFen == 2_850 })

            try await store.record(.init(kind: .expense, amountFen: 2_350, accountID: bank), date: day("2025-01-15"))
            try await store.record(.init(kind: .expense, amountFen: 6_800, accountID: card), date: day("2025-01-16"))
            try await store.recordBalanceCheck(
                accountID: bank, observedFen: 494_000, expectedLedgerFen: 494_800, date: end)
            let before = try await store.snapshot(on: end)
            #expect(before.balanceChecks.first?.remainingFen == -800)

            // Match the migrated lunch and fill the missing bus fare without a balance adjustment.
            let lines = [AgentTestLedger.lunch, "2025-01-29 08:12:00,云朵公交,支出,8.00,工资卡,成功,WX029"]
            try await AgentTestLedger.load(lines, into: store)
            let review = try await store.snapshot(on: end)
            let event = try #require(review.imports.pending.first)
            try await store.resolveImport(event, as: .match(lunch.id))
            let statement = try await store.closeStatement(
                accountID: card, closesOn: end, dueOn: day("2025-02-10"), reportedFen: 18_800)
            let closed = try await store.snapshot(on: end)
            #expect(closed.balanceChecks.first?.remainingFen == 0 && closed.imports.pending.isEmpty)
            #expect(closed.cashFen == 494_000 && closed.creditDebtFen == 18_800)
            #expect(closed.entries.filter { !$0.historical }.map(\.expenseFen).reduce(0, +) == 12_800)

            try await store.addBill(name: "房租", amountFen: 120_000, dueOn: "2025-02-05", accountID: bank)
            try await store.addIncomePlan(name: "月薪", amountFen: 800_000, firstDueOn: "2025-02-28", accountID: bank)
            let next = try await store.snapshot(on: day("2025-02-01"))
            let forecast = try CashOutlook(snapshot: next, days: 30)
            #expect(next.cashFen == 494_000 && next.plan.projection?.discretionaryFen == 355_200)
            #expect(forecast.closingWithoutReceiptsFen == 355_200 && forecast.closingCashFen == 1_155_200)
            try await store.repay(statementID: statement, from: bank, amountFen: 18_800, date: day("2025-02-10"))
            let paid = try await store.snapshot(on: day("2025-02-10"))
            #expect(paid.cashFen == 475_200 && paid.creditDebtFen == 0)
            #expect(paid.plan.projection?.discretionaryFen == next.plan.projection?.discretionaryFen)
        }
    }
}
