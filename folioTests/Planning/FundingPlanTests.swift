import Foundation
import Testing

@testable import folio

struct FundingPlanTests {
    private func goal(_ name: String, fixed: Int64? = nil, percent: Int? = nil, saved: Int64 = 0, paused: Bool = false)
        -> SavingsGoal
    {
        SavingsGoal(
            id: name, draft: .init(name: name, monthlyFen: fixed, incomePercent: percent, paused: paused),
            revision: 0, reservedFen: saved, monthlyNetFen: saved, positions: saved > 0 ? ["A": saved] : [:], events: []
        )
    }

    private func entry(_ day: String, _ amount: Int64, income: Bool = false) -> LedgerEntry {
        LedgerEntry(
            id: day, draft: .init(kind: income ? .income : .expense, amountFen: amount, accountID: "A"),
            accountName: "工资卡", destinationName: nil, occurredAt: .distantPast, businessDay: day,
            reversedAt: nil, statementID: nil, linkedBill: nil, originalExpenseID: nil, refundedFen: 0,
            historical: false)
    }

    private func wish(_ name: String, _ status: WishStatus) -> Wish {
        Wish(
            id: name, draft: .init(name: name, targetFen: 60_000), status: status, reservedFen: 0, revision: 1,
            purchaseID: nil, releasedFen: 0, convertedFen: 0, changes: [])
    }

    private func basis(
        cash: Int64 = 200_000, other: Int64 = 0, held: Int64 = 0, spent: Int64 = 0,
        today: String = "2025-03-10", cadence: PlanningCadence = .once("2025-03-20"),
        settings: PlanningSettings = .init(dailyFloorFen: 5000),
        goals: [SavingsGoal] = [], wishes: [Wish] = [], wishReserve: Int64 = 0,
        entries: [LedgerEntry] = [], pending: Bool = false, bill: Int64 = 0, credit: Int64 = 0
    ) throws -> FundingBasis {
        let window = try #require(PlanningWindow(today: today, cadence: cadence))
        let accounts = [
            LedgerAccount(id: "A", name: "工资卡", kind: .bank, balanceFen: cash, heldFen: held, openingDay: "2024-01-01"),
            LedgerAccount(id: "B", name: "储蓄卡", kind: .bank, balanceFen: other, heldFen: 0, openingDay: "2024-01-01"),
        ]
        let book = try SavingsBook(
            goals: goals, today: today, entries: entries, accounts: accounts, hasPending: pending)
        let bills = [
            PlannedBill(
                id: "R", name: "房租", amountFen: bill, dueOn: "2025-03-12", accountID: "A", monthlyDay: nil,
                seriesID: nil)
        ]
        let payments = [
            CreditDue(
                id: "H", name: "花呗", dueOn: "2025-03-11", payerID: "A", amountFen: credit, estimated: true,
                creditID: "H", statementID: nil)
        ]
        let debts = [
            SpendingPlan.Debt(
                id: "H", policy: .fullPrincipal,
                installments: [
                    .init(sequence: 1, dueInWindow: true, principalFen: credit),
                    .init(sequence: 2, dueInWindow: false, principalFen: 5000),
                ])
        ]
        let available = cash + other - held
        let plan = CashPlan(
            window: window, settings: settings, cashFen: available, accounts: accounts,
            bills: bill > 0 ? bills : [], payments: credit > 0 ? payments : [], debts: credit > 0 ? debts : [],
            wishesFen: wishReserve, savingsFen: book.totalFen, spentToday: spent)
        let line = StatementLine(
            id: "1", row: 1, kind: .payment, direction: .outgoing, amountFen: 100, date: .distantPast,
            dateOnly: false, merchant: "咖啡", method: "银行卡", category: nil, externalID: nil, reason: nil)
        let evidence = ImportEvidence(
            batchID: "I", source: .alipay, scope: "scope", line: line, accountID: nil, reason: nil,
            conflictsWith: nil, acceptedVersionFen: nil, linkID: nil, transactionID: nil, createdEntry: false,
            hasActiveEntry: false,
            state: "pending", undone: false)
        let ledger = LedgerSnapshot(
            accounts: accounts, creditAccounts: [], entries: entries + (spent > 0 ? [entry(today, spent)] : []),
            cashFen: available, todayExpenseFen: spent,
            imports: .init(pending: pending ? [evidence] : [], batches: [], linked: [:]), wishes: wishes, savings: book,
            plan: plan)
        return try FundingBasis(snapshot: ledger, limitFen: 3000)
    }

    @Test func trialsWorkBothWaysAndLeaveAnyRoundingRemainderInTheBudget() throws {
        let base = try basis()
        let fixed = try FundingPlan(.save(50_000), basis: base)
        #expect(fixed.savingsFen == 50_000 && fixed.unassignedFen == 50_000)
        #expect(fixed.todayFen == 15_000 && fixed.dailyFen == 15_000 && fixed.weekFen == 105_000)
        let reverse = try FundingPlan(.daily(8000), basis: base)
        #expect(reverse.savingsFen == 120_000 && reverse.weekFen == 56_000)
        let maximum = try FundingPlan(.maximum, basis: base)
        #expect(maximum.maximumFen == 150_000 && maximum.savingsFen == maximum.maximumFen)
        let penny = try FundingPlan(.save(1), basis: base)
        #expect(penny.dailyFen == 19_999 && penny.spendingFen == 199_999)
        #expect(base.forecast.discretionaryFen == 200_000 && base.book.totalFen == 0)
    }

    @Test func unrealisticRequestsExposeTheirGapWithoutOfferingToAllocate() throws {
        let base = try basis()
        let high = try FundingPlan(.save(156_789), basis: base)
        #expect(high.shortOfRequestFen == 6789 && high.savingsFen == 150_000 && !high.canAllocate)
        let costly = try FundingPlan(.daily(25_000), basis: base)
        #expect(costly.shortOfRequestFen == 50_000 && costly.savingsFen == 0 && !costly.canAllocate)
        let low = try FundingPlan(.daily(1), basis: base)
        #expect(low.raisedToLivingFloor && low.savingsFen == 150_000 && low.spendingFen == 50_000)
        #expect(throws: PlanningError.invalidAmount) { try FundingPlan(.save(0), basis: base) }
        #expect(throws: PlanningError.invalidAmount) { try FundingPlan(.daily(-1), basis: base) }
        #expect(throws: SpendingPlan.Failure.amountOverflow) { try FundingPlan(.daily(.max), basis: base) }
    }

    @Test func neverSpendsFutureIncomeOrCountsTodayTwice() throws {
        let base = try basis(
            spent: 6000, cadence: .rolling, goals: [goal("按收入", percent: 25)],
            entries: [entry("2025-03-12", 1_000_000, income: true), entry("2025-02-28", 100_000, income: true)])
        let plan = try FundingPlan(.balanced, basis: base)
        #expect(plan.window.days == 30 && !plan.window.usesPayday)
        #expect(plan.savings.isEmpty && plan.savingsFen == 0 && plan.maximumFen == 55_000)
        let reverse = try FundingPlan(.daily(6500), basis: base)
        #expect(reverse.todayFen == 500 && reverse.weekFen == 39_500 && reverse.savingsFen == 11_000)
    }

    @Test func monthlyFloorIsProtectedOnEachSideOfTheMonthBoundary() throws {
        let base = try basis(
            spent: 20, today: "2024-02-28", cadence: .once("2024-03-03"), settings: .init(monthlyFloorFen: 3101))
        let maximum = try FundingPlan(.maximum, basis: base)
        #expect(maximum.todayFen == 86 && maximum.weekFen == 393 && maximum.weekDays == 4)
        let trial = try FundingPlan(.daily(103), basis: base)
        #expect(trial.todayFen == 86 && trial.weekFen == 398 && trial.raisedToLivingFloor)
        #expect(trial.spendingFen == 398 && trial.savingsFen == 199_602)
    }

    @Test func eachObligationAndHoldReducesRoomOnce() throws {
        let base = try basis(
            held: 1000, settings: .init(emergencyFen: 9000, dailyFloorFen: 5000),
            goals: [goal("备用", saved: 10_000)], wishReserve: 8000, bill: 50_000, credit: 30_000)
        let plan = try FundingPlan(.maximum, basis: base)
        #expect(base.forecast.committedFen == 80_000 && base.forecast.protectedFen == 32_000)
        #expect(base.locations[0].roomFen == 109_000 && base.forecast.discretionaryFen == 87_000)
        #expect(plan.estimated && plan.savingsFen == 37_000 && plan.spendingFen == 50_000)
    }

    @Test func theSameCardCannotFundSavingsAndAPaymentEvenWithOtherMoney() throws {
        let base = try basis(cash: 10_000, other: 200_000, goals: [goal("旅行", saved: 7000)], bill: 6000)
        let result = try FundingPlan(.maximum, basis: base)
        #expect(base.cashPlan.gaps.isEmpty && base.forecast.discretionaryFen == 197_000)
        #expect(result.strained.first?.shortfallFen == 3000 && result.strained.first?.firstShortDay == "2025-03-12")
        #expect(result.maximumFen == nil && !result.canAllocate && result.savingsFen == 0)
    }

    @Test func shoppingConsumesTheDailyTrialButDoesNotReplaceMealsAndTransport() throws {
        let ledger = try basis(
            cash: 194_000, settings: .init(dailyFloorFen: 1000), entries: [entry("2025-03-10", 6000)])
        let daily = try FundingPlan(.daily(8000), basis: ledger)
        #expect(daily.todayFen == 2000 && daily.weekFen == 50_000 && daily.savingsFen == 120_000)
        let tight = try FundingPlan(.daily(6500), basis: ledger)
        #expect(tight.todayFen == 1000 && tight.weekFen == 40_000 && tight.raisedToLivingFloor)
        #expect(try FundingPlan(.maximum, basis: ledger).savingsFen == 184_000)
    }

    @Test func overdraftsAndHoldsAreIncludedInTheAmountNeededToTopUpAPayer() throws {
        let base = try basis(cash: -2000, other: 200_000, goals: [goal("旅行", saved: 1000)], bill: 6000)
        let result = try FundingPlan(.balanced, basis: base)
        #expect(base.cashPlan.gaps.first?.amountFen == 8000)
        #expect(result.strained.first?.shortfallFen == 9000)
        #expect(result.strained.first?.firstShortDay == "2025-03-10")
        #expect(!result.canAllocate)
        let held = try basis(cash: 1000, other: 200_000, held: 3000, bill: 6000)
        #expect(held.locations.first?.shortfallFen == 8000)
    }

    @Test func incompleteDataAndShortfallsDoNotOfferSavings() throws {
        let pending = try FundingPlan(.save(20_000), basis: basis(goals: [goal("旅行", fixed: 10_000)], pending: true))
        #expect(pending.pendingCount == 1 && pending.savings.isEmpty && !pending.canAllocate)
        let unknown = try FundingPlan(.daily(8000), basis: basis(settings: .init()))
        #expect(unknown.needsLivingCost && unknown.maximumFen == nil && unknown.savingsFen == 120_000)
        let shortage = try FundingPlan(.maximum, basis: basis(cash: 25_000, bill: 30_000))
        #expect(shortage.cashGapFen == 5000 && shortage.budgetGapFen == 55_000 && !shortage.canAllocate)
        #expect(shortage.savingsFen == 0 && shortage.spendingFen == 0)
    }

    @Test func goalsAndWishesShareOneEnvelopeInPriorityOrder() throws {
        let goals = [goal("暂停", fixed: 50_000, paused: true), goal("旅行", fixed: 70_000), goal("备用", percent: 25)]
        let base = try basis(
            goals: goals, wishes: [wish("观察", .watching), wish("耳机", .saving), wish("搁置", .paused)],
            entries: [entry("2025-03-05", 200_000, income: true)])
        let plan = try FundingPlan(.balanced, basis: base)
        #expect(plan.savings.map(\.amountFen) == [50_000, 70_000] && plan.savings.map(\.name) == ["备用", "旅行"])
        #expect(plan.wishes.map(\.name) == ["耳机"] && plan.wishesFen == 30_000)
        #expect(plan.savingsFen + plan.wishesFen + plan.spendingFen == 200_000)
        let capped = try FundingPlan(.save(55_000), basis: base)
        #expect(capped.savings.map(\.amountFen) == [50_000, 5000] && capped.wishes.isEmpty)
    }

    @Test func measuredPaceKeepsTheUnusedPartOfTodayAndShowsTheCostOfCuttingBack() throws {
        let base = try basis(
            spent: 6000,
            entries: [
                entry("2025-03-03", 21_000), entry("2025-03-05", 14_000), entry("2025-03-06", 21_000),
            ])
        let plan = try FundingPlan(.balanced, basis: base)
        #expect(plan.paceFen == 8000 && plan.spendingFen == 74_000 && plan.savingsFen == 126_000)
        #expect(plan.todayFen == 2000 && plan.weekFen == 50_000 && plan.reductionFen == 0)
        let strict = try FundingPlan(.maximum, basis: base)
        #expect(strict.reductionFen == 2900 && strict.savingsFen == 155_000)
    }
}
