import Testing

@testable import folio

struct SpendingPlanTests {
    private func laptop(_ policy: SpendingPlan.ReservePolicy) -> SpendingPlan {
        let payments = (1...24).map { period in
            SpendingPlan.Installment(sequence: period, dueInWindow: period == 1, principalFen: 62_500)
        }
        return SpendingPlan(
            cashFen: 2_000_000, fixedPaymentsFen: 500_000,
            debts: [.init(id: "laptop", policy: policy, installments: payments)],
            emergencyFen: 300_000
        )
    }

    @Test func installmentPolicyOnlyChangesTheExtraReserve() throws {
        let cases: [(SpendingPlan.ReservePolicy, Int64)] = [
            (.currentPeriod, 1_137_500), (.nextPeriods(3), 1_012_500),
            (.nextPeriods(6), 825_000), (.fullPrincipal, -300_000),
        ]
        for (policy, expected) in cases {
            let result = try laptop(policy).project()
            #expect(result.outstandingPrincipalFen == 1_500_000)
            #expect(result.dueFen == 62_500)
            #expect(result.projectedCashFen == 1_437_500)
            #expect(result.discretionaryFen == expected)
        }
    }

    @Test func existingEarmarkCoversCurrentAndFuturePaymentsOnlyOnce() throws {
        var plan = laptop(.nextPeriods(3))
        plan.debts[0].earmarkedFen = 500_000
        let result = try plan.project()
        #expect(result.extraDebtReserveFen == 437_500)
        #expect(result.discretionaryFen == 700_000)
    }

    @Test func earmarkedFeeDoesNotReplaceLaterPrincipal() throws {
        var plan = laptop(.fullPrincipal)
        plan.debts[0].installments = [
            .init(sequence: 1, dueInWindow: false, principalFen: 10_000, feeFen: 1_000),
            .init(sequence: 2, dueInWindow: false, principalFen: 10_000, feeFen: 1_000),
        ]
        plan.debts[0].earmarkedFen = 11_000
        let before = try plan.project()
        #expect(before.extraDebtReserveFen == 21_000)
        plan.debts[0].installments[0].dueInWindow = true
        let after = try plan.project()
        #expect(after.dueFen == 11_000)
        #expect(after.extraDebtReserveFen == 10_000)
        #expect(after.discretionaryFen == before.discretionaryFen)
    }

    @Test func oneDebtCannotUseAnotherDebtsEarmark() throws {
        var plan = laptop(.nextPeriods(3))
        plan.debts.append(
            .init(
                id: "phone", policy: .currentPeriod,
                installments: [
                    .init(sequence: 1, dueInWindow: false, principalFen: 80_000)
                ], earmarkedFen: 80_000))
        let result = try plan.project()
        #expect(result.outstandingPrincipalFen == 1_580_000)
        #expect(result.extraDebtReserveFen == 125_000 + 80_000)
        #expect(result.discretionaryFen == 932_500)
    }

    @Test func paidAndPartiallyPaidInstallmentsKeepRemainingCharges() throws {
        var plan = laptop(.nextPeriods(2))
        plan.debts[0].installments = [
            .init(sequence: 1, dueInWindow: true, principalFen: 0),
            .init(sequence: 2, dueInWindow: true, principalFen: 300, interestFen: 10, feeFen: 2),
            .init(sequence: 3, dueInWindow: false, principalFen: 500, interestFen: 5, feeFen: 4),
            .init(sequence: 4, dueInWindow: false, principalFen: 500, feeFen: 8),
        ]
        let result = try plan.project()
        #expect(result.outstandingPrincipalFen == 1_300)
        #expect(result.dueFen == 312)
        #expect(result.extraDebtReserveFen == 509)
        plan.debts[0].policy = .fullPrincipal
        #expect(try plan.project().extraDebtReserveFen == 1_000)
    }

    @Test func nextPeriodCanFallOutsideTheCurrentCashWindow() throws {
        var plan = laptop(.currentPeriod)
        plan.debts[0].installments[0].dueInWindow = false
        let current = try plan.project()
        plan.debts[0].policy = .nextPeriods(1)
        let next = try plan.project()
        #expect(current.extraDebtReserveFen == 0)
        #expect(next.extraDebtReserveFen == 62_500)
        #expect(current.projectedCashFen == next.projectedCashFen)
    }

    @Test func currentDuesIncludeOverdueRowsEvenBeyondRequestedCount() throws {
        var plan = laptop(.nextPeriods(1))
        plan.debts[0].installments[1].dueInWindow = true
        let result = try plan.project()
        #expect(result.dueFen == 125_000)
        #expect(result.extraDebtReserveFen == 0)
    }

    @Test func futureBillMovingIntoWindowDoesNotConsumeTheSameMoneyTwice() throws {
        var plan = SpendingPlan(
            cashFen: 1_000_000, fixedPaymentsFen: 500_000,
            debts: [
                .init(
                    id: "huabei", policy: .fullPrincipal,
                    installments: [
                        .init(sequence: 1, dueInWindow: false, principalFen: 300_000)
                    ])
            ],
            remainingLivingCostFen: 20 * 8_000
        )
        let initial = try plan.project()
        #expect(initial.projectedCashFen == 500_000)
        #expect(initial.discretionaryFen == 200_000)
        #expect(initial.availableToAllocateFen == 40_000)
        plan.debts[0].installments[0].dueInWindow = true
        let current = try plan.project()
        #expect(current.projectedCashFen == 200_000)
        #expect(current.discretionaryFen == initial.discretionaryFen)
        plan.cashFen = 700_000
        plan.debts[0].installments[0].principalFen = 0
        #expect(try plan.project().discretionaryFen == initial.discretionaryFen)
    }

    @Test func livingCostOnlyLimitsNewAllocations() throws {
        var plan = SpendingPlan(cashFen: 200_000, fixedPaymentsFen: 0, wishesFen: 40_000)
        #expect(try plan.project().availableToAllocateFen == nil)
        plan.remainingLivingCostFen = 170_000
        let result = try plan.project()
        #expect(result.projectedCashFen == 200_000)
        #expect(result.discretionaryFen == 160_000)
        #expect(result.availableToAllocateFen == 0)
    }

    @Test func invalidOrIncompleteInputsCannotSilentlyInflateAvailableCash() {
        typealias Failure = SpendingPlan.Failure
        var plan = laptop(.nextPeriods(0))
        #expect(throws: Failure.invalidPolicy) { try plan.project() }
        plan = laptop(.currentPeriod)
        plan.debts.append(plan.debts[0])
        #expect(throws: Failure.duplicateDebt) { try plan.project() }
        plan = laptop(.currentPeriod)
        plan.debts[0].installments[2].dueInWindow = true
        #expect(throws: Failure.invalidSchedule) { try plan.project() }
        plan = laptop(.currentPeriod)
        plan.debts[0].installments[1].sequence = 1
        #expect(throws: Failure.invalidSchedule) { try plan.project() }
        plan = laptop(.currentPeriod)
        plan.debts[0].earmarkedFen = 1_500_001
        #expect(throws: Failure.excessEarmark) { try plan.project() }
        #expect(throws: Failure.unknownCash) {
            try SpendingPlan(cashFen: nil, fixedPaymentsFen: 0).project()
        }
        #expect(throws: Failure.negativeAmount) {
            try SpendingPlan(cashFen: 500, fixedPaymentsFen: -100).project()
        }
    }

    @Test func amountOverflowIsReportedInsteadOfTrapping() {
        var plan = laptop(.currentPeriod)
        plan.debts[0].installments[0].interestFen = .max
        #expect(throws: SpendingPlan.Failure.amountOverflow) { try plan.project() }
        plan = SpendingPlan(cashFen: 0, fixedPaymentsFen: .max, wishesFen: 1)
        #expect(throws: SpendingPlan.Failure.amountOverflow) { try plan.project() }
    }
}
