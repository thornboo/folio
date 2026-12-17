import Testing

@testable import folio

struct CashForecastTests {
    private func window(until end: String = "2025-01-10") throws -> PlanningWindow {
        try #require(PlanningWindow(today: "2025-01-05", cadence: .once(end)))
    }

    private func bill(_ name: String, _ due: String, _ amount: Int64, payer: String? = nil) -> PlannedBill {
        PlannedBill(
            id: name, name: name, amountFen: amount, dueOn: due, accountID: payer, monthlyDay: nil, seriesID: nil)
    }

    private func payment(_ day: String, _ amount: Int64, estimated: Bool = false) -> CreditDue {
        CreditDue(
            id: day, name: "花呗", dueOn: day, payerID: nil, amountFen: amount,
            estimated: estimated, creditID: "card", statementID: estimated ? nil : day)
    }

    private var card: CreditAccount {
        CreditAccount(
            id: "card", name: "花呗", kind: .payLater, openingDay: "2024-12-01", limitFen: 50_000,
            statementDay: 6, paymentDay: 8, payFromID: nil, outstandingFen: 0, unbilledFen: 0,
            unbilled: [], statements: [])
    }

    @Test func overdueAndSameDayPaymentsKeepTheirEvidenceAndPaydayIsExcluded() throws {
        let bills = [
            bill("发薪日房租", "2025-01-10", 50_000), bill("车费", "2025-01-09", 1),
            bill("网费", "2025-01-05", 800), bill("水费", "2025-01-08", 1500), bill("房租", "2025-01-01", 3200),
        ]
        let debt = SpendingPlan.Debt(
            id: "loan", policy: .currentPeriod,
            installments: [
                .init(sequence: 1, dueInWindow: true, principalFen: 900, interestFen: 80, feeFen: 20),
                .init(sequence: 2, dueInWindow: true, principalFen: 3500),
                .init(sequence: 3, dueInWindow: false, principalFen: 1800),
            ])
        let plan = CashPlan(
            window: try window(), settings: .init(reserveFutureCredit: false), cashFen: 10_000, bills: bills,
            payments: [
                payment("2025-01-10", 1800), payment("2025-01-08", 3500, estimated: true), payment("2025-01-04", 1000),
            ], debts: [debt])
        let forecast = try CashForecast(plan: plan)
        #expect(forecast.days.map(\.day) == ["2025-01-05", "2025-01-08", "2025-01-09"])
        #expect(forecast.days.map(\.dueFen) == [5000, 5000, 1])
        #expect(forecast.days.map(\.balanceFen) == [5000, 0, -1])
        #expect(forecast.days.map(\.hasEstimates) == [false, true, false])
        let today = try #require(forecast.days.first)
        #expect(today.items.map(\.dueOn).sorted() == ["2025-01-01", "2025-01-04", "2025-01-05"])
        #expect(today.items.first { $0.name == "花呗" }?.amountFen == 1000)
        #expect(forecast.firstCashGapDay == "2025-01-09")
        #expect(forecast.firstBudgetGapDay == "2025-01-09")
        #expect(forecast.cashGapFen == 1 && forecast.budgetGapFen == 1)
        #expect(forecast.finalCashFen == -1 && forecast.discretionaryFen == -1)
        #expect(forecast.livingCostFen == nil && forecast.remainingFen == -1)
    }

    @Test func protectedFundsAndDailyNeedsCanRunShortOnADayWithoutBills() throws {
        let future = SpendingPlan.Debt(
            id: "loan", policy: .fullPrincipal,
            installments: [.init(sequence: 1, dueInWindow: false, principalFen: 4000)], earmarkedFen: 1000)
        let plan = CashPlan(
            window: try window(), settings: .init(emergencyFen: 1000, dailyFloorFen: 2000), cashFen: 16_799,
            bills: [bill("房租", "2025-01-09", 5000)], payments: [payment("2025-01-10", 4000, estimated: true)],
            debts: [future], wishesFen: 2000, savingsFen: 3000, spentToday: 1200)
        let forecast = try CashForecast(plan: plan)
        #expect(forecast.days.map(\.day) == ["2025-01-09"])
        #expect(forecast.days.first?.hasEstimates == false)
        #expect(forecast.openingCashFen == 16_799 && forecast.finalCashFen == 11_799)
        #expect(forecast.discretionaryFen == 1799 && forecast.livingCostFen == 8800)
        #expect(forecast.remainingFen == -7001 && forecast.budgetGapFen == 7001)
        #expect(forecast.firstBudgetGapDay == "2025-01-08")
        #expect(forecast.firstCashGapDay == nil && forecast.cashGapFen == 0)
    }

    @Test func monthlyFloorSpreadsTheRemainderAcrossLeapFebruaryAndMarch() throws {
        let period = try #require(PlanningWindow(today: "2024-02-28", cadence: .once("2024-03-03")))
        let plan = CashPlan(
            window: period, settings: .init(monthlyFloorFen: 3101), cashFen: 292, spentToday: 20)
        let forecast = try CashForecast(plan: plan)
        // Feb 28 and 29 each get 106 fen, Mar 1 gets 101 and Mar 2 gets 100.
        #expect(forecast.livingCostFen == 393)
        #expect(forecast.firstBudgetGapDay == "2024-03-01")
        #expect(forecast.budgetGapFen == 101 && forecast.cashGapFen == 0)
        #expect(forecast.days.isEmpty && forecast.firstCashGapDay == nil)
    }

    @Test func firstShortDayMatchesEveryOneFenBoundaryAcrossMonthEnd() throws {
        let days = ["2024-02-28", "2024-02-29", "2024-03-01", "2024-03-02", "2024-03-03"]
        let period = try #require(PlanningWindow(today: days[0], cadence: .once("2024-03-04")))
        let bills = [
            bill("逾期", "2024-02-27", 150), bill("房租", days[2], 400),
            bill("水费", days[4], 80), bill("下期", "2024-03-04", 900),
        ]
        // Independent, cumulative daily totals. Today's 150 fen already spent covers only today.
        let payments: [Int64] = [150, 150, 550, 550, 630]
        let living: [Int64] = [0, 106, 207, 307, 407]
        let needs = days.indices.map { payments[$0] + living[$0] + 200 }
        for threshold in Set(payments + needs).sorted() {
            for cash in [threshold - 1, threshold] {
                let plan = CashPlan(
                    window: period, settings: .init(emergencyFen: 200, monthlyFloorFen: 3101),
                    cashFen: cash, bills: bills, spentToday: 150)
                let result = try CashForecast(plan: plan)
                let cashDay = payments.firstIndex { $0 > cash }.map { days[$0] }
                let budgetDay = needs.firstIndex { $0 > cash }.map { days[$0] }
                #expect(result.firstCashGapDay == cashDay, "cash = \(cash)")
                #expect(result.firstBudgetGapDay == budgetDay, "cash = \(cash)")
            }
        }
    }

    @Test func expiredPaydayFallsBackToThirtyDaysWithoutAssumingSalaryOrLivingCosts() throws {
        let period = try #require(PlanningWindow(today: "2025-01-05", cadence: .once("2025-01-05")))
        let plan = CashPlan(
            window: period, settings: .init(), cashFen: 200,
            bills: [bill("最后一天", "2025-02-03", 200), bill("区间外", "2025-02-04", 100)])
        let forecast = try CashForecast(plan: plan)
        #expect(forecast.days.map(\.day) == ["2025-02-03"])
        #expect(forecast.finalCashFen == 0 && forecast.remainingFen == 0)
        #expect(forecast.livingCostFen == nil)
        #expect(forecast.firstCashGapDay == nil && forecast.firstBudgetGapDay == nil)
    }

    @Test func openingDeficitsExistTodayEvenWithoutScheduledPayments() throws {
        let period = try window()
        let negative = CashPlan(window: period, settings: .init(), cashFen: -50)
        let cash = try CashForecast(plan: negative)
        #expect(cash.days.isEmpty && cash.cashGapFen == 50)
        #expect(cash.firstCashGapDay == period.today && cash.firstBudgetGapDay == period.today)
        let reserved = CashPlan(window: period, settings: .init(), cashFen: 50, savingsFen: 80)
        let budget = try CashForecast(plan: reserved)
        #expect(budget.firstCashGapDay == nil && budget.cashGapFen == 0)
        #expect(budget.firstBudgetGapDay == period.today && budget.budgetGapFen == 30)
    }

    @Test func oneTimePaydayBeyondAYearChecksTheLastDayToTheFen() throws {
        let period = try window(until: "2026-01-06")
        let plan = CashPlan(window: period, settings: .init(dailyFloorFen: 1), cashFen: 365)
        let forecast = try CashForecast(plan: plan)
        #expect(forecast.days.isEmpty && forecast.firstCashGapDay == nil)
        #expect(forecast.livingCostFen == 366 && forecast.budgetGapFen == 1)
        #expect(forecast.firstBudgetGapDay == "2026-01-05")
    }

    @Test func aShortPayerAndItsHoldAreNotChargedToCombinedCashTwice() throws {
        let payer = LedgerAccount(
            id: "a", name: "工资卡", kind: .bank, balanceFen: 2000, heldFen: 1500, openingDay: "2025-01-01")
        let wallet = LedgerAccount(
            id: "b", name: "零钱", kind: .wallet, balanceFen: 3000, heldFen: 0, openingDay: "2025-01-01")
        let plan = CashPlan(
            window: try window(), settings: .init(), cashFen: 3500, accounts: [payer, wallet],
            bills: [bill("电费", "2025-01-08", 2000, payer: payer.id)])
        let forecast = try CashForecast(plan: plan)
        #expect(plan.gaps.first?.amountFen == 1500)
        #expect(forecast.openingCashFen == 3500 && forecast.finalCashFen == 1500)
        #expect(forecast.cashGapFen == 0 && forecast.budgetGapFen == 0)
    }

    @Test func aDiscountedCashPurchaseReleasesTheWholeWishAndPreservesOtherReserves() throws {
        let plan = CashPlan(
            window: try window(), settings: .init(emergencyFen: 1000), cashFen: 22_000,
            bills: [bill("房租", "2025-01-09", 8000)], wishesFen: 12_000, savingsFen: 1000)
        let trial = try plan.simulate(amountFen: 9000, applyingWishFen: 12_000)
        let forecast = try CashForecast(plan: plan, trial: trial)
        #expect(forecast.openingCashFen == 13_000 && forecast.finalCashFen == 5000)
        #expect(forecast.days.map(\.balanceFen) == [5000])
        #expect(forecast.discretionaryFen == 3000 && forecast.remainingFen == 3000)
        #expect(try CashForecast(plan: plan).remainingFen == 0)
        #expect(plan.wishesFen == 12_000)
    }

    @Test func mealTrialReplacesOnlyTodaysUnspentLivingAllowance() throws {
        let plan = CashPlan(window: try window(), settings: .init(dailyFloorFen: 1000), cashFen: 4800, spentToday: 400)
        let trial = try plan.simulate(amountFen: 900, countsAsLiving: true)
        let forecast = try CashForecast(plan: plan, trial: trial)
        #expect(forecast.openingCashFen == 3900 && forecast.finalCashFen == 3900)
        #expect(forecast.livingCostFen == 4000 && forecast.budgetGapFen == 100)
        #expect(forecast.firstBudgetGapDay == "2025-01-09")
        #expect(try CashForecast(plan: plan).livingCostFen == 4600)
    }

    @Test func creditTrialIsDueOnItsPaymentDayAndKeepsTodaysCash() throws {
        let plan = CashPlan(
            window: try window(), settings: .init(), cashFen: 2000,
            bills: [bill("租金", "2025-01-07", 1000)], wishesFen: 500)
        let trial = try plan.simulate(amountFen: 2000, credit: card, applyingWishFen: 500)
        let forecast = try CashForecast(plan: plan, trial: trial)
        #expect(forecast.openingCashFen == 2000 && forecast.finalCashFen == -1000)
        #expect(forecast.days.map(\.day) == ["2025-01-07", "2025-01-08"])
        #expect(forecast.days.map(\.balanceFen) == [1000, -1000])
        #expect(forecast.days.last?.hasEstimates == true)
        #expect(forecast.firstCashGapDay == trial.dueOn && forecast.cashGapFen == 1000)
        #expect(forecast.budgetGapFen == 1000)
    }

    @Test(arguments: [false, true])
    func aCreditTrialDueOnPaydayOnlyProtectsItsReserve(_ protect: Bool) throws {
        let plan = CashPlan(
            window: try window(until: "2025-01-08"), settings: .init(reserveFutureCredit: protect),
            cashFen: 4000, bills: [bill("房租", "2025-01-07", 1000)], wishesFen: 1200)
        let trial = try plan.simulate(amountFen: 3000, credit: card, applyingWishFen: 1200)
        let forecast = try CashForecast(plan: plan, trial: trial)
        #expect(trial.dueOn == plan.window.endExclusive)
        #expect(forecast.days.map(\.dueFen) == [1000])
        #expect(forecast.finalCashFen == 3000 && forecast.cashGapFen == 0)
        #expect(forecast.remainingFen == (protect ? 0 : 1800))
        #expect(forecast.firstBudgetGapDay == nil)
    }

    @Test func unmatchedSchedulesAndUnknownBalancesCannotShowASafeForecast() throws {
        let period = try window()
        let debt = SpendingPlan.Debt(
            id: "debt", policy: .currentPeriod,
            installments: [.init(sequence: 1, dueInWindow: true, principalFen: 1000)])
        let mismatch = CashPlan(
            window: period, settings: .init(), cashFen: 3000, payments: [payment("2025-01-09", 999)], debts: [debt])
        let absent = CashPlan(window: period, settings: .init(), cashFen: nil)
        let broken = CashPlan(window: period, settings: .init(), cashFen: 3000, issue: .missingSchedule)
        let invalidDay = CashPlan(
            window: period, settings: .init(), cashFen: 3000, bills: [bill("待核实", "2025-02-29", 100)])
        for plan in [mismatch, absent, broken, invalidDay] {
            #expect(throws: (any Error).self) { _ = try CashForecast(plan: plan) }
        }
    }

    @Test func extremeValuesAreExactOrRejectedWithoutTrapping() throws {
        let period = try window()
        let exact = CashPlan(
            window: period, settings: .init(), cashFen: .max, bills: [bill("大额", "2025-01-06", .max)])
        let result = try CashForecast(plan: exact)
        #expect(result.finalCashFen == 0 && result.firstCashGapDay == nil)
        let gapOverflow = CashPlan(window: period, settings: .init(), cashFen: .min)
        let floorOverflow = CashPlan(window: period, settings: .init(dailyFloorFen: 1), cashFen: -Int64.max)
        #expect(throws: (any Error).self) { _ = try CashForecast(plan: gapOverflow) }
        #expect(throws: (any Error).self) { _ = try CashForecast(plan: floorOverflow) }
    }
}
