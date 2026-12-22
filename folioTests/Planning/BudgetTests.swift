import Foundation
import Testing

@testable import folio

struct BudgetTests {
    private func day(_ text: String) throws -> Date { try #require(CreditCycle.date(text)) }

    @Test func cyclesKeepTheirAnchorAndRejectAnEditAcrossMidnight() async throws {
        let short = try BudgetCycle.payday(31).period(on: "2025-02-28")
        #expect(short.start == "2025-02-28" && short.end == "2025-03-30")
        #expect(try BudgetCycle.payday(31).period(on: "2025-03-31").end == "2025-04-29")
        #expect(try BudgetCycle.weekly.period(on: "2025-01-05").start == "2024-12-30")
        #expect(try BudgetCycle.custom("2025-03-03", "2025-03-03").period(on: "2025-03-01").days == 1)
        try await AgentTestLedger.withLedger { store, _ in
            let today = try day("2025-03-30")
            try await store.addBudget(.init(cycle: .payday(31), scope: .init(), limitFen: 30_000), date: today)
            let budget = try #require(try await store.snapshot(on: today).budgets.first)
            await #expect(throws: BudgetError.stale) {
                try await store.changeBudget(budget, edit: .period(1000), date: day("2025-03-31"))
            }
        }
    }

    @Test func overlappingScopesFollowNetSpendWithoutReservingAnyMoney() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let today = try day("2025-01-10")
            let bank = try #require(try await store.snapshot(on: today).accounts.first?.id)
            try await store.savePlanning(.init(emergencyFen: 10_000, dailyFloorFen: 1000))
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 1,
                paymentDay: 10, payFromID: bank, date: day("2025-01-01"))
            let purchase = try await store.record(
                .init(
                    kind: .expense, amountFen: 12_000,
                    accountID: card, category: "餐饮"), date: today)
            try await store.record(.init(kind: .expense, amountFen: 2000, accountID: bank, category: "交通"), date: today)
            let before = try await store.snapshot(on: today)
            try await store.addProject(name: "旅行", assigningTo: purchase)
            let tagged = try await store.snapshot(on: today)
            let meal = try #require(tagged.expenseCategories.first { $0.path == "餐饮" })
            let trip = try #require(tagged.projects.first)
            for scope in [
                BudgetScope(), .init(category: meal), .init(project: trip), .init(category: meal, project: trip),
            ] {
                try await store.addBudget(.init(cycle: .monthly, scope: scope, limitFen: 16_000), date: today)
            }
            await #expect(throws: BudgetError.duplicate) {
                try await store.addBudget(
                    .init(
                        cycle: .monthly, scope: .init(category: .init(id: "preset.餐饮", path: "餐饮")),
                        limitFen: 10_000), date: today)
            }
            let snapshot = try await store.snapshot(on: today)
            let review = try BudgetReview(snapshot: snapshot)
            #expect(review.active.map(\.spentFen) == [14_000, 12_000, 12_000, 12_000])
            #expect(review.alerts.count == 4 && review.alerts.allSatisfy { $0.status == .fast })
            #expect(review.suggestions.isEmpty)
            #expect(snapshot.cashFen == before.cashFen && snapshot.entries.count == before.entries.count)
            let old = try #require(before.plan.projection)
            let new = try #require(snapshot.plan.projection)
            #expect(
                old.discretionaryFen == new.discretionaryFen && old.availableToAllocateFen == new.availableToAllocateFen
            )
            let refund = try await store.refund(expenseID: purchase, amountFen: 6000, date: today)
            let net = try BudgetReview(snapshot: await store.snapshot(on: today))
            #expect(net.active.map(\.spentFen) == [8000, 6000, 6000, 6000])
            #expect(net.alerts.count == 1)
            try await store.reverse(transactionID: refund, date: today)
            try await store.assignProject(entryID: purchase, projectID: nil)
            let removed = try BudgetReview(snapshot: await store.snapshot(on: today))
            #expect(removed.active.map(\.spentFen) == [14_000, 12_000, 0, 0])
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func splitExpensesMatchTheSamePortionAcrossProgressAndHistory() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let today = try day("2025-01-08")
            let bank = try #require(try await store.snapshot(on: today).accounts.first?.id)
            try await store.addProject(name: "旅行")
            for date in ["2025-01-01", "2025-01-04", "2025-01-07"] {
                try await store.record(
                    .init(kind: .expense, amountFen: 2000, accountID: bank, category: "餐饮"), date: day(date))
            }
            let original = try await store.snapshot(on: today)
            let meal = try #require(original.expenseCategories.first { $0.path == "餐饮" })
            let trip = try #require(original.projects.first)
            for entry in original.entries {
                try await store.splitExpense(
                    entry,
                    parts: [
                        .init(kind: .personal, name: "", amountFen: 100, category: meal, project: trip),
                        .init(kind: .personal, name: "", amountFen: 200, category: meal, project: trip),
                        .init(kind: .personal, name: "", amountFen: 400, category: meal),
                        .init(kind: .personal, name: "", amountFen: 500, project: trip),
                        .init(kind: .advance, name: "同行人", amountFen: 800),
                    ])
            }
            let scopes = [
                BudgetScope(), .init(category: meal), .init(project: trip), .init(category: meal, project: trip),
            ]
            for scope in scopes {
                try await store.addBudget(.init(cycle: .monthly, scope: scope, limitFen: 5000), date: today)
            }
            let review = try BudgetReview(snapshot: await store.snapshot(on: today))
            let history = try #require(review.history)
            let estimates = try scopes.map { try history.suggestion(for: $0, cycle: .weekly)?.amountFen }
            #expect(review.active.allSatisfy { $0.entries.count == 3 })
            #expect(review.active.map(\.spentFen) == [3600, 2100, 2400, 900])
            #expect(estimates == [3600, 2100, 2400, 900])
        }
    }

    @Test func aFutureGapProtectsInterestAndFeesWithoutChargingLoanPrincipal() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let today = try day("2025-01-02")
            let bank = try #require(try await store.snapshot(on: today).accounts.first?.id)
            try await store.createFinancing(
                .init(
                    kind: .consumer, name: "消费贷", cashAccountID: bank,
                    terms: .init(principalFen: 8000, count: 1, firstDueOn: "2025-01-20", interestFen: 1500, feeFen: 500)
                ),
                date: today)
            try await store.addBill(name: "房租", amountFen: 520_000, dueOn: "2025-02-05")
            try await store.addIncomePlan(name: "工资", amountFen: 100_000, firstDueOn: "2025-02-10")
            try await store.addBudget(.init(cycle: .monthly, scope: .init(), limitFen: 100_000), date: today)
            let snapshot = try await store.snapshot(on: today)
            let report = try await AgentCoordinator.analyze(snapshot)
            #expect(report.outlook?.firstBudgetGapDay == "2025-02-05")
            #expect(report.budgetReview?.adjustments.first?.proposedFen == 2000)
            #expect(report.budgetSignals == [.budgetAdjustment])
            #expect(!report.previewSelection(retaining: nil).contains(.budgetAdjustment))
            #expect(report.previewSelection(retaining: [.budgetAdjustment]) == [.budgetAdjustment])
            #expect(report.evidence(for: .budgetAdjustment)?.contains(Yuan.format(2000)) == true)
            #expect(snapshot.plan.projection?.discretionaryFen == 498_000)
        }
    }

    @Test func historyAndConfirmedAdjustmentsUsePostedFactsAndExpire() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let today = try day("2025-04-01")
            let bank = try #require(try await store.snapshot(on: today).accounts.first?.id)
            for (date, fen) in [("2025-01-01", 1000), ("2025-02-01", 2000), ("2025-03-05", 3000)] {
                try await store.record(
                    .init(kind: .expense, amountFen: Int64(fen), accountID: bank, category: "学习"), date: day(date))
            }
            try await store.record(.init(kind: .income, amountFen: 100_000, accountID: bank), date: day("2025-02-10"))
            try await store.record(.init(kind: .income, amountFen: 50_000, accountID: bank), date: day("2025-03-14"))
            let review = try BudgetReview(snapshot: await store.snapshot(on: today))
            let suggestion = try #require(review.suggestions.first(where: { $0.draft.scope.isTotal }))
            #expect(suggestion.amountFen == 2334)
            try await store.addBudget(.init(cycle: .monthly, scope: .init(), limitFen: 100_000), date: today)
            let before = try await store.snapshot(on: today)
            let budget = try #require(before.budgets.first)
            let stale = try #require(try BudgetReview(snapshot: before).adjustments.first)
            #expect(stale.proposedFen == 50_000 && budget.limitFen == 100_000)
            try await store.record(.init(kind: .expense, amountFen: 1000, accountID: bank), date: today)
            await #expect(throws: BudgetError.stale) {
                try await store.changeBudget(budget, edit: .accept(stale), date: today)
            }
            let updated = try await store.snapshot(on: today)
            let proposal = try #require(try BudgetReview(snapshot: updated).adjustments.first)
            let request = UUID()
            for _ in 0..<2 {
                try await store.changeBudget(budget, edit: .accept(proposal), requestID: request, date: today)
            }
            let adjusted = try await store.snapshot(on: today)
            let temporary = try #require(adjusted.budgets.first)
            #expect(temporary.limitFen == 50_500 && temporary.standardFen == 100_000)
            #expect(adjusted.plan.projection?.discretionaryFen == updated.plan.projection?.discretionaryFen)
            #expect(adjusted.entries.count == updated.entries.count && adjusted.cashFen == updated.cashFen)
            #expect(try await store.snapshot(on: day("2025-05-01")).budgets.first?.limitFen == 100_000)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
            try await store.changeBudget(temporary, edit: .restore, date: today)
            let original = try #require(try await store.snapshot(on: today).budgets.first)
            #expect(original.temporaryFen == nil && original.limitFen == 100_000)
            try await store.changeBudget(original, edit: .archive, date: today)
            #expect(try await store.snapshot(on: today).budgets.isEmpty)
        }
    }
}
