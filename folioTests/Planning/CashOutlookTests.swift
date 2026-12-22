import Foundation
import Testing

@testable import folio

struct CashOutlookTests {
    private func day(_ date: String) throws -> Date { try #require(CreditCycle.date(date)) }

    @Test func salariesStayOutsideCashUntilReceivedAndReversingReopensOnlyThatOccurrence() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let today = try day("2025-01-01")
            let before = try await store.snapshot(on: today)
            let bank = try #require(before.accounts.first?.id)
            try await store.addIncomePlan(name: "月薪", amountFen: 100_000, firstDueOn: "2025-01-31", accountID: bank)
            try await store.addIncomePlan(
                name: "兼职", amountFen: 30_000, firstDueOn: "2025-01-20", kind: .partTime,
                recurrence: .once, isVariable: true)
            let book = try await store.snapshot(on: today)
            #expect(book.entries.isEmpty && book.cashFen == before.cashFen)
            #expect(book.plan.projection?.discretionaryFen == before.plan.projection?.discretionaryFen)
            let fixed = book.plannedIncomes.filter { !$0.isVariable }
            #expect(fixed.prefix(3).map(\.dueOn) == ["2025-01-31", "2025-02-28", "2025-03-31"])
            let horizons = try CashOutlook.horizons.map { try CashOutlook(snapshot: book, days: $0) }
            #expect(horizons.map(\.closingCashFen) == [500_000, 700_000, 800_000])
            #expect(try CashOutlook(snapshot: book, days: 30, includeVariable: true).closingCashFen == 530_000)
            let payday = try day("2025-01-31")
            let due = try await store.snapshot(on: payday)
            #expect(due.cashFen == 500_000 && due.plan.projection?.discretionaryFen == 500_000)
            let salary = try #require(fixed.first)
            let request = UUID()
            let entry = try await store.receiveIncome(
                salary, into: bank, amountFen: 98_000, requestID: request, date: payday)
            _ = try await store.receiveIncome(salary, into: bank, amountFen: 98_000, requestID: request, date: payday)
            let paid = try await store.snapshot(on: payday)
            #expect(paid.entries.count == 1 && paid.cashFen == 598_000)
            #expect(paid.plan.projection?.discretionaryFen == 598_000)
            #expect(try CashOutlook(snapshot: paid, days: 30).closingCashFen == 698_000)
            await #expect(throws: IncomePlanError.self) {
                try await store.receiveIncome(salary, into: bank, amountFen: 98_000, date: payday)
            }
            try await store.reverse(transactionID: entry)
            let reversed = try await store.snapshot(on: day("2025-02-01"))
            #expect(reversed.cashFen == before.cashFen && reversed.plannedIncomes.contains(salary))
            let forecast = try CashOutlook(snapshot: reversed, days: 30)
            #expect(forecast.unconfirmedIncomeCount == 2 && forecast.regularIncomeFen == 100_000)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func anExistingReceiptCanBeLinkedAndUnlinkedWithoutChangingCash() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let today = try day("2025-01-09")
            let initial = try await store.snapshot(on: today)
            let bank = try #require(initial.accounts.first?.id)
            try await store.addIncomePlan(name: "工资", amountFen: 80_000, firstDueOn: "2025-01-10", accountID: bank)
            let before = try await store.snapshot(on: today)
            let stale = try #require(before.plannedIncomes.first)
            let entry = try await store.record(
                .init(kind: .income, amountFen: 79_000, accountID: bank, category: "工资"), date: today)
            let book = try await store.snapshot(on: today)
            let item = try #require(book.plannedIncomes.first)
            #expect(item.candidateIDs == [entry])
            #expect(try CashOutlook(snapshot: book, days: 30).closingCashFen == 579_000)
            await #expect(throws: IncomePlanError.self) {
                try await store.receiveIncome(stale, into: bank, amountFen: 80_000, date: today)
            }
            try await store.linkIncome(item, to: entry)
            let linked = try await store.snapshot(on: today)
            let link = try #require(linked.entries.first?.linkedIncome)
            #expect(linked.cashFen == 579_000 && linked.plannedIncomes.first?.dueOn == "2025-02-10")
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
            try await store.unlinkIncome(id: link.id, from: entry)
            let reopened = try await store.snapshot(on: today)
            #expect(reopened.cashFen == linked.cashFen && reopened.plannedIncomes.first == item)
            try await store.cancelIncome(item)
            let next = try #require(reopened.plannedIncomes.dropFirst().first)
            try await store.cancelIncome(next, stopRepeating: true)
            let stopped = try await store.snapshot(on: today)
            #expect(stopped.plannedIncomes.isEmpty && stopped.cashFen == 579_000)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func weeklyAndQuarterlyBillsUseTheWholeHorizonButKeepTheCurrentWindow() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let today = try day("2025-01-01")
            try await store.addBill(name: "交通", amountFen: 100, dueOn: "2025-01-01", recurrence: .weekly)
            try await store.addBill(name: "房租", amountFen: 10_000, dueOn: "2025-01-01", recurrence: .quarterly)
            let book = try await store.snapshot(on: today)
            let skip = try #require(book.plan.bills.first { $0.dueOn == "2025-01-08" })
            try await store.cancelBill(skip)
            let after = try await store.snapshot(on: today)
            let reports = try CashOutlook.horizons.map { try CashOutlook(snapshot: after, days: $0) }
            #expect(reports.map(\.billsFen) == [10_400, 10_800, 11_200])
            #expect(after.plan.fixedPaymentsFen == 10_400 && after.plan.bills.count == 7)
            #expect(PlanRecurrence.yearly.next(after: "2024-02-29", anchorDay: 29) == "2025-02-28")
            #expect(PlanRecurrence.quarterly.next(after: "2025-02-28", anchorDay: 31) == "2025-05-31")
        }
    }

    @Test func aSameDayDepositCannotHideTheLowPointOrThePayerShortfall() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let today = try day("2025-01-01")
            let card = try await store.addAccount(name: "扣款卡", kind: .bank, openingFen: 10_000, date: today)
            try await store.savePlanning(.init(emergencyFen: 25_000))
            try await store.addBill(name: "房租", amountFen: 550_000, dueOn: "2025-01-10", accountID: card)
            try await store.addIncomePlan(
                name: "月薪", amountFen: 100_000, firstDueOn: "2025-01-10", accountID: card, recurrence: .once)
            let book = try await store.snapshot(on: today)
            let report = try CashOutlook(snapshot: book)
            #expect(report.firstCashGapDay == "2025-01-10" && report.cashGapFen == 40_000)
            #expect(report.firstBudgetGapDay == "2025-01-10" && report.budgetGapFen == 65_000)
            #expect(report.payerGaps.first?.amountFen == 540_000)
            #expect(report.closingCashFen == 60_000 && report.remainingFen == 35_000)
            #expect(book.plan.projection?.discretionaryFen == -65_000)
            let reportWithGap = try await AgentCoordinator.analyze(book)
            #expect(reportWithGap.homeSignal == .cashGap)
        }
    }

    @Test func latePayAndObservedSpendingAreSeparateStressTests() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let today = try day("2025-01-08")
            let start = try await store.snapshot(on: today)
            let bank = try #require(start.accounts.first?.id)
            for date in ["2025-01-01", "2025-01-04", "2025-01-07"] {
                try await store.record(
                    .init(kind: .expense, amountFen: 7_000, accountID: bank, category: "餐饮"), date: day(date))
            }
            try await store.record(
                .init(kind: .expense, amountFen: 1_000, accountID: bank, category: "餐饮"), date: today)
            try await store.savePlanning(.init(dailyFloorFen: 2_000))
            try await store.addBill(name: "房租", amountFen: 420_000, dueOn: "2025-01-25")
            try await store.addIncomePlan(name: "工资", amountFen: 25_000, firstDueOn: "2025-01-18")
            let book = try await store.snapshot(on: today)
            let report = try CashOutlook(snapshot: book, days: 30)
            #expect(report.livingCostFen == 59_000 && report.closingCashFen == 24_000)
            #expect(report.cashGapFen == 0 && report.firstGapWithoutReceipts == "2025-02-06")
            #expect(report.closingWithoutReceiptsFen == -1_000)
            #expect(book.plan.projection?.availableToAllocateFen == 0)
            #expect(report.guidance.contains { $0.contains("餐饮") && $0.contains(Yuan.format(6_000)) })
        }
    }

    @Test func installmentPrincipalIsReleasedOnPaymentAndOnlyFeesAddPressure() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let today = try day("2025-01-03")
            let opening = try await store.snapshot(on: today)
            let bank = try #require(opening.accounts.first?.id)
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 10, paymentDay: 20, payFromID: bank, date: day("2025-01-01"))
            let purchase = try await store.record(
                .init(kind: .expense, amountFen: 120_000, accountID: card), date: day("2025-01-02"))
            try await store.createFinancing(
                .init(
                    kind: .purchase, name: "家电", cashAccountID: bank,
                    terms: .init(
                        principalFen: 120_000, count: 2, firstDueOn: "2025-02-15", feeFen: 600, policy: .fullPrincipal),
                    sourceID: purchase), date: today)
            try await store.addIncomePlan(name: "劳务", amountFen: 30_000, firstDueOn: "2025-03-11", recurrence: .once)
            let book = try await store.snapshot(on: today)
            let report = try CashOutlook(snapshot: book)
            #expect(report.periods.map(\.remainingFen) == [380_000, 379_700, 409_400])
            #expect(report.repaymentsFen == 120_600 && report.peakRepaymentFen == 60_300)
            #expect(report.repaymentRatio == 402 && report.pressureHigh)
            let analysis = try await AgentCoordinator.analyze(book)
            #expect(analysis.homeSignal == .repaymentPressure)
            #expect(!analysis.previewSelection(retaining: nil).contains(.repaymentPressure))
            #expect(report.protectedFen == 0 && report.remainingFen == report.closingCashFen)
            #expect(book.plan.projection?.discretionaryFen == 380_000)
        }
    }
}
