import Foundation
import Testing

@testable import folio

struct WishImpactTests {
    private func withLedger(_ run: (LedgerStore, Date) async throws -> Void) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try await LedgerStore.open(at: folder.appending(path: "ledger.sqlite"))
        let today = try #require(CreditCycle.date("2025-01-01"))
        try await run(store, today)
        try await store.close()
    }

    private func fundedWish(_ store: LedgerStore, saved: Int64 = 60_000) async throws -> Wish {
        let id = try await store.addWish(.init(name: "耳机", targetFen: 120_000))
        let original = try #require(try await store.snapshot().wishes.first { $0.id == id })
        try await store.adjustWish(original, by: saved)
        return try #require(try await store.snapshot().wishes.first { $0.id == id })
    }

    @Test func cashReleasesOnlyThisWishAndADiscountCanIncreaseSpendingRoom() async throws {
        try await withLedger { store, today in
            let bank = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000, date: today)
            try await store.savePlanning(.init(emergencyFen: 300_000))
            let wish = try await fundedWish(store)
            let otherID = try await store.addWish(.init(name: "书", targetFen: 20_000))
            let other = try #require(try await store.snapshot().wishes.first { $0.id == otherID })
            try await store.adjustWish(other, by: 20_000)
            let snapshot = try await store.snapshot(on: today)
            let full = try WishImpact(wish: wish, in: snapshot)
            #expect(full.priceFen == 120_000)
            #expect(full.before.discretionaryFen == 120_000 && full.after.discretionaryFen == 60_000)
            #expect(full.after.finalCashFen == 380_000 && full.after.remainingFen == 60_000)

            let sale = try WishImpact(wish: wish, in: snapshot, payment: .account(bank), priceFen: 50_000)
            #expect(sale.appliedFen == 50_000 && sale.releasedFen == 10_000)
            #expect(sale.after.discretionaryFen == 130_000 && sale.additionalGapFen == 0)
            let unchanged = try await store.snapshot(on: today)
            #expect(unchanged.entries.isEmpty && unchanged.wishes == snapshot.wishes)
            #expect(unchanged.cashFen == 500_000 && unchanged.plan.wishesFen == 80_000)

            try await store.recordWishPurchase(wish, from: bank, amountFen: sale.priceFen, date: today)
            let bought = try await store.snapshot(on: today)
            #expect(bought.plan.wishesFen == 20_000 && bought.cashFen == sale.after.finalCashFen)
            #expect(bought.plan.projection?.discretionaryFen == sale.after.discretionaryFen)
            let closed = try #require(bought.wishes.first { $0.id == wish.id })
            #expect(throws: WishError.closed) { _ = try WishImpact(wish: closed, in: bought) }
        }
    }

    @Test(arguments: [AccountKind.payLater, .creditCard], [true, false])
    func paydayRepaymentProtectsOnlyTheAppropriateAmount(_ kind: AccountKind, _ protect: Bool) async throws {
        try await withLedger { store, today in
            let bank = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000, date: today)
            let card = try await store.addCreditAccount(
                name: "信用支付", kind: kind, limitFen: 300_000, statementDay: 10, paymentDay: 20,
                payFromID: bank, date: today)
            try await store.savePlanning(.init(cadence: .monthly(20), reserveFutureCredit: protect))
            let wish = try await fundedWish(store)
            let snapshot = try await store.snapshot(on: today)
            let impact = try WishImpact(wish: wish, in: snapshot, payment: .credit(card))
            #expect(impact.trial.dueOn == snapshot.plan.window.endExclusive)
            #expect(impact.after.days.isEmpty)
            #expect(impact.after.openingCashFen == 500_000 && impact.after.finalCashFen == 500_000)
            #expect(impact.after.discretionaryFen == (protect ? 380_000 : 440_000))
            #expect(impact.futureUnreservedFen == (protect ? 0 : 60_000))
            let discount = try WishImpact(wish: wish, in: snapshot, payment: .credit(card), priceFen: 50_000)
            #expect(discount.futureUnreservedFen == 0 && discount.after.discretionaryFen == 450_000)
            #expect(try await store.snapshot().creditDebtFen == 0)
            try await store.recordWishPurchase(wish, from: card, amountFen: impact.priceFen, date: today)
            let actual = try await store.snapshot(on: today)
            #expect(actual.creditDebtFen == 120_000 && actual.cashFen == impact.after.finalCashFen)
            #expect(actual.plan.projection?.discretionaryFen == impact.after.discretionaryFen)
        }
    }

    @Test func aPayerGapIsIncrementalAndNeverDeductedAgainFromCombinedCash() async throws {
        try await withLedger { store, today in
            let bank = try await store.addAccount(name: "扣款卡", kind: .bank, openingFen: 160_000, date: today)
            let wallet = try await store.addAccount(name: "余额", kind: .wallet, openingFen: 340_000, date: today)
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, limitFen: 300_000, statementDay: 10, paymentDay: 20,
                payFromID: bank, date: today)
            try await store.savePlanning(.init(cadence: .monthly(21), reserveFutureCredit: false))
            let wish = try await fundedWish(store)
            try await store.addBill(name: "房租", amountFen: 180_000, dueOn: "2025-01-08", accountID: bank)
            let snapshot = try await store.snapshot(on: today)
            #expect(snapshot.plan.gaps.first?.amountFen == 20_000)
            for payment in [AgentScenario.Payment.account(bank), .credit(card)] {
                let impact = try WishImpact(wish: wish, in: snapshot, payment: payment)
                #expect(impact.trial.payerGap?.amountFen == 140_000 && impact.additionalPayerGapFen == 120_000)
                #expect(impact.after.finalCashFen == 200_000 && impact.after.discretionaryFen == 200_000)
                #expect(impact.after.cashGapFen == 0 && impact.futureUnreservedFen == 0)
            }
            let alternate = try WishImpact(wish: wish, in: snapshot, payment: .account(wallet))
            #expect(alternate.additionalPayerGapFen == 0 && alternate.after.finalCashFen == 200_000)
        }
    }

    @Test func existingBudgetGapIsNotAttributedToThePurchaseAndLivingAllowanceIsRecalculated() async throws {
        try await withLedger { store, today in
            try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000, date: today)
            let wish = try await fundedWish(store)
            try await store.savePlanning(.init(cadence: .monthly(20), emergencyFen: 300_000, dailyFloorFen: 10_000))
            let snapshot = try await store.snapshot(on: today)
            let shopping = try WishImpact(wish: wish, in: snapshot)
            #expect(shopping.before.budgetGapFen == 50_000 && shopping.after.budgetGapFen == 110_000)
            #expect(shopping.additionalGapFen == 60_000 && shopping.after.cashGapFen == 0)
            #expect(shopping.before.firstBudgetGapDay == "2025-01-15")
            #expect(shopping.changesFirstShortDay && shopping.after.firstBudgetGapDay == "2025-01-09")
            let meal = try WishImpact(wish: wish, in: snapshot, countsAsLiving: true)
            #expect(meal.after.remainingFen == -100_000 && meal.additionalGapFen == 50_000)
            #expect(meal.after.firstBudgetGapDay == "2025-01-10")
            let discount = try WishImpact(wish: wish, in: snapshot, priceFen: 30_000)
            #expect(discount.after.budgetGapFen == 20_000 && discount.additionalGapFen == 0)
            #expect(!discount.changesFirstShortDay)
        }
    }

    @Test func aNewCashGapStartsOnTheUncoveredBillDay() async throws {
        try await withLedger { store, today in
            try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 200_000, date: today)
            let wish = try await fundedWish(store)
            try await store.addBill(name: "房租", amountFen: 110_000, dueOn: "2025-01-08")
            let snapshot = try await store.snapshot(on: today)
            let impact = try WishImpact(wish: wish, in: snapshot)
            #expect(impact.before.cashGapFen == 0 && impact.before.firstCashGapDay == nil)
            #expect(impact.after.firstCashGapDay == "2025-01-08" && impact.after.firstBudgetGapDay == "2025-01-08")
            #expect(impact.after.cashGapFen == 30_000 && impact.additionalGapFen == 30_000)
        }
    }

    @Test func fullyFundedWishCanLeaveTheBudgetUnchangedButMakeABillUnpayable() async throws {
        try await withLedger { store, today in
            try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 140_000, date: today)
            let wish = try await fundedWish(store, saved: 120_000)
            try await store.addBill(name: "房租", amountFen: 50_000, dueOn: "2025-01-08")
            let snapshot = try await store.snapshot(on: today)
            let impact = try WishImpact(wish: wish, in: snapshot)
            #expect(impact.before.budgetGapFen == 30_000 && impact.additionalGapFen == 0)
            #expect(impact.additionalCashGapFen == 30_000 && impact.after.firstCashGapDay == "2025-01-08")
            let report = try await AgentCoordinator.analyze(snapshot)
            #expect(report.signals == [.reserveGap, .wishGap])
            #expect(report.evidence(for: .wishGap)?.contains("¥300.00") == true)
        }
    }

    @Test func coolingAndInsufficientFundsAllowReadOnlyComparisonWithoutBypassingValidation() async throws {
        try await withLedger { store, today in
            let draft = WishDraft(name: "相机", targetFen: 120_000, coolingUntil: Date().addingTimeInterval(86_400))
            try await store.addWish(draft)
            let empty = try await store.snapshot(on: today)
            let wish = try #require(empty.wishes.first)
            #expect(throws: PlanningError.unavailable) { _ = try WishImpact(wish: wish, in: empty) }
            let bank = try await store.addAccount(name: "卡", kind: .bank, openingFen: 40_000, date: today)
            try await store.addAccount(name: "钱包", kind: .wallet, openingFen: 200_000, date: today)
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, limitFen: 50_000, statementDay: 10, paymentDay: 20, date: today)
            let snapshot = try await store.snapshot(on: today)
            #expect(try WishImpact(wish: wish, in: snapshot, payment: .account(bank)).trial.insufficientCash)
            #expect(try WishImpact(wish: wish, in: snapshot, payment: .credit(card)).trial.exceedsLimit)
            let cash = try WishImpact(wish: wish, in: snapshot)
            #expect(!cash.trial.insufficientCash)
            for payment in [
                AgentScenario.Payment.credit(bank), .account(card), .account("missing"), .credit("missing"),
            ] {
                #expect(throws: LedgerError.invalidAccount) {
                    _ = try WishImpact(wish: wish, in: snapshot, payment: payment)
                }
            }
            for price: Int64 in [0, -1, .min] {
                #expect(throws: WishError.invalidAmount) {
                    _ = try WishImpact(wish: wish, in: snapshot, priceFen: price)
                }
            }
            await #expect(throws: WishError.cooling) {
                try await store.recordWishPurchase(wish, from: bank, amountFen: 10_000, date: today)
            }
            let after = try await store.snapshot(on: today)
            #expect(after.entries.isEmpty && after.wishes == snapshot.wishes && after.creditDebtFen == 0)
        }
    }

    @Test func staleUnknownAndCancelledWishesCannotReuseAReservation() async throws {
        try await withLedger { store, today in
            try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000, date: today)
            let before = try await store.snapshot(on: today)
            let wish = try await fundedWish(store)
            #expect(throws: WishError.stale) { _ = try WishImpact(wish: wish, in: before) }
            try await store.setWish(wish, status: .paused)
            let current = try await store.snapshot(on: today)
            let paused = try #require(current.wishes.first)
            #expect(throws: WishError.stale) { _ = try WishImpact(wish: wish, in: current) }
            #expect(try WishImpact(wish: paused, in: current).after.discretionaryFen == 380_000)
            try await store.setWish(paused, status: .cancelled)
            let cancelled = try await store.snapshot(on: today)
            let closed = try #require(cancelled.wishes.first)
            #expect(throws: WishError.closed) { _ = try WishImpact(wish: closed, in: cancelled) }
        }
    }
}
