import Testing

@testable import folio

struct CashPlanTests {
    private func window(_ day: String = "2025-01-01", until end: String = "2025-01-26") throws -> PlanningWindow {
        try #require(PlanningWindow(today: day, cadence: .once(end)))
    }

    @Test func simulationPreservesCashAndShowsShortfalls() throws {
        let plan = CashPlan(
            window: try window(), settings: .init(emergencyFen: 30_000, dailyFloorFen: 7000), cashFen: 230_000)
        #expect(plan.projection?.discretionaryFen == 200_000)
        #expect(plan.dailyFen == 8000)
        #expect(plan.projection?.availableToAllocateFen == 25_000)
        let result = try plan.simulate(amountFen: 50_000)
        #expect(result.projection.discretionaryFen == 150_000 && result.dailyFen == 6000)
        #expect(result.projection.availableToAllocateFen == 0)
        let over = try plan.simulate(amountFen: 250_000)
        #expect(over.projection.discretionaryFen == -50_000 && over.dailyFen == 0 && over.insufficientCash)
        #expect(plan.projection?.discretionaryFen == 200_000)
        #expect(throws: PlanningError.invalidAmount) { try plan.simulate(amountFen: 0) }
    }

    @Test func futureCreditCanBeProtectedFromTheDayOfPurchase() throws {
        let card = CreditAccount(
            id: "card", name: "花呗", kind: .payLater, openingDay: "2024-12-01", limitFen: 10_000,
            statementDay: 20, paymentDay: 10, payFromID: nil, outstandingFen: 0, unbilledFen: 0,
            unbilled: [], statements: [])
        for reserve in [true, false] {
            let plan = CashPlan(window: try window(), settings: .init(reserveFutureCredit: reserve), cashFen: 25_000)
            let attempt = try plan.simulate(amountFen: 12_000, credit: card)
            #expect(attempt.dueOn == "2025-02-10" && attempt.exceedsLimit)
            #expect(attempt.projection.projectedCashFen == 25_000)
            #expect(attempt.projection.discretionaryFen == (reserve ? 13_000 : 25_000))
            #expect(plan.projection?.discretionaryFen == 25_000)
        }
        let long = CashPlan(
            window: try window(until: "2025-02-11"), settings: .init(reserveFutureCredit: false), cashFen: 25_000)
        #expect(try long.simulate(amountFen: 4500, credit: card).projection.dueFen == 4500)
    }

    @Test func livingCostOnlyUsesTodaysPortionAndRespectsMonthLengths() throws {
        let daily = PlanningSettings(dailyFloorFen: 1500)
        #expect(try daily.remainingLivingCost(in: window(), spentToday: 2700) == 36_000)
        #expect(try daily.remainingLivingCost(in: window(), spentToday: 1200) == 36_300)
        let monthly = PlanningSettings(monthlyFloorFen: 30_001)
        #expect(try monthly.remainingLivingCost(in: window("2024-02-01", until: "2024-03-01"), spentToday: 0) == 30_001)
        #expect(try monthly.remainingLivingCost(in: window("2024-02-01", until: "2024-04-01"), spentToday: 0) == 60_002)
    }

    @Test func missingCashAndExtremeValuesDoNotBecomeSpendingPower() throws {
        let period = try window()
        let unknown = CashPlan(window: period, settings: .init(), cashFen: nil)
        #expect(unknown.projection == nil && unknown.dailyFen == nil)
        #expect(throws: PlanningError.unavailable) { try unknown.simulate(amountFen: 100) }
        let below = CashPlan(window: period, settings: .init(), cashFen: -1)
        #expect(below.projection?.discretionaryFen == -1)
        #expect(throws: SpendingPlan.Failure.amountOverflow) {
            try CashPlan(window: period, settings: .init(), cashFen: .min).simulate(amountFen: 1)
        }
        let overflow = CashPlan(window: period, settings: .init(emergencyFen: 1), cashFen: .min)
        #expect(overflow.projection == nil && overflow.issue == .unavailable)
        let floor = CashPlan(window: period, settings: .init(dailyFloorFen: .max), cashFen: 100)
        #expect(floor.projection == nil && floor.issue == .unavailable)
    }

    @Test func payerShortfallIncludesNegativeBalancesAndHoldsExactlyOnce() throws {
        let payer = LedgerAccount(
            id: "a", name: "卡", kind: .bank, balanceFen: -5_000, heldFen: 1_000, openingDay: "2025-01-01")
        let bill = PlannedBill(
            id: "b", name: "物业", amountFen: 2_000, dueOn: "2025-01-10", accountID: "a", monthlyDay: nil, seriesID: nil)
        let result = CashPlan(
            window: try window(), settings: .init(), cashFen: 94_000, accounts: [payer], bills: [bill])
        #expect(result.gaps.first?.amountFen == 8_000)
        #expect(result.projection?.discretionaryFen == 92_000)
    }

    @Test func trialDistinguishesExactlyEnoughFromShortAndChecksThePaymentCard() throws {
        let period = try window()
        let bank = LedgerAccount(
            id: "bank", name: "日用卡", kind: .bank, balanceFen: 1000, heldFen: 0, openingDay: period.today)
        let cash = LedgerAccount(
            id: "cash", name: "钱包", kind: .wallet, balanceFen: 100_000, heldFen: 0, openingDay: period.today)
        let card = CreditAccount(
            id: "card", name: "信用卡", kind: .creditCard, openingDay: period.today, limitFen: nil,
            statementDay: 8, paymentDay: 17, payFromID: bank.id, outstandingFen: 0, unbilledFen: 0, unbilled: [],
            statements: [])
        let plan = CashPlan(
            window: period, settings: .init(dailyFloorFen: 4000), cashFen: 101_000, accounts: [bank, cash])
        let exact = try plan.simulate(amountFen: 1000, credit: card)
        #expect(exact.payerGap == nil && exact.projection.livingShortfallFen == 0)
        #expect(exact.projection.availableToAllocateFen == 0)
        let short = try plan.simulate(amountFen: 5000, credit: card)
        #expect(short.projection.discretionaryFen == 96_000)
        #expect(short.projection.livingShortfallFen == 4000)
        #expect(short.payerGap?.amountFen == 4000 && short.payerGap?.firstShortDay == "2025-01-17")
        #expect(plan.gaps.isEmpty && plan.projection?.discretionaryFen == 101_000)
        let deferred = CashPlan(
            window: try window(until: "2025-01-17"), settings: .init(), cashFen: 101_000, accounts: [bank, cash])
        #expect(try deferred.simulate(amountFen: 5000, credit: card).payerGap == nil)
        #expect(deferred.projection?.livingShortfallFen == nil)
    }

    @Test func trialReusesOnlyTodaysUnspentLivingAllowance() throws {
        let plan = CashPlan(
            window: try window(), settings: .init(dailyFloorFen: 7_000),
            cashFen: 200_000, wishesFen: 10_000, spentToday: 4_000)
        let shopping = try plan.simulate(amountFen: 20_000, applyingWishFen: 10_000)
        let meals = try plan.simulate(amountFen: 20_000, applyingWishFen: 10_000, countsAsLiving: true)
        #expect(shopping.projection.discretionaryFen == 180_000 && shopping.projection.availableToAllocateFen == 9_000)
        #expect(meals.projection.discretionaryFen == 180_000 && meals.projection.availableToAllocateFen == 12_000)
        #expect(plan.wishesFen == 10_000 && plan.livingCostFen == 171_000)
    }
}
