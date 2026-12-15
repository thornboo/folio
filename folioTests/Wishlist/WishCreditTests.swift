import Foundation
import Testing

@testable import folio

struct WishCreditTests {
    private func withCredit(
        _ kind: AccountKind, limit: Int64 = 200_000,
        _ body: (LedgerStore, String, String) async throws -> Void
    ) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try await LedgerStore.open(at: folder.appending(path: "ledger.sqlite"))
        let start = try day(1)
        let bank = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000, date: start)
        let card = try await store.addCreditAccount(
            name: "信用支付", kind: kind, limitFen: limit, statementDay: 10, paymentDay: 20,
            payFromID: bank, date: start)
        try await body(store, bank, card)
        try await store.close()
    }

    private func day(_ number: Int) throws -> Date {
        try #require(CreditCycle.date(String(format: "2025-01-%02d", number)))
    }

    private func fundedWish(_ store: LedgerStore, saved: Int64) async throws -> Wish {
        let id = try await store.addWish(.init(name: "耳机", targetFen: 120_000))
        let initial = try #require(try await store.snapshot().wishes.first { $0.id == id })
        try await store.adjustWish(initial, by: saved)
        let funded = try #require(try await store.snapshot().wishes.first { $0.id == id })
        #expect(funded.status == .saving && funded.reservedFen == saved)
        return funded
    }

    @Test(arguments: [AccountKind.payLater, .creditCard], [true, false])
    func paymentsConsumeAndUndoRestoresOnlyConvertedSavings(_ kind: AccountKind, _ protectFuture: Bool) async throws {
        try await withCredit(kind) { store, bank, card in
            let start = try day(1)
            try await store.savePlanning(.init(cadence: .monthly(20), reserveFutureCredit: protectFuture))
            let wish = try await fundedWish(store, saved: 60_000)
            let request = UUID()
            let expense = try await store.recordWishPurchase(
                wish, from: card, amountFen: 120_000, requestID: request, date: start)
            let retry = try await store.recordWishPurchase(
                wish, from: card, amountFen: 120_000, requestID: request, date: start)
            #expect(retry == expense)

            // The payment is due exactly on payday, outside the initial observation window.
            let pending = try await store.snapshot(on: start)
            let held: Int64 = protectFuture ? 120_000 : 60_000
            #expect(pending.entries.map(\.id) == [expense])
            #expect(pending.cashFen == 500_000 && pending.todayExpenseFen == 120_000)
            #expect(pending.creditAccounts.first?.unbilledFen == 120_000)
            #expect(pending.wishes.first?.status == .achieved && pending.wishes.first?.purchaseID == expense)
            #expect(pending.plan.wishesFen == 0 && pending.wishes.first?.convertedFen == 60_000)
            #expect(pending.plan.projection?.projectedCashFen == 500_000)
            #expect(pending.plan.projection?.extraDebtReserveFen == held)
            #expect(pending.plan.projection?.discretionaryFen == 500_000 - held)

            let bill = try await store.closeStatement(
                accountID: card, closesOn: day(10), dueOn: day(20), reportedFen: 120_000)
            await #expect(throws: CreditError.billedPurchase) { try await store.reverse(transactionID: expense) }
            let billed = try await store.snapshot(on: start)
            #expect(billed.creditAccounts.first?.billedFen == 120_000 && billed.todayExpenseFen == 120_000)
            #expect(billed.plan.wishesFen == 0 && billed.wishes.first?.purchaseID == expense)
            #expect(billed.plan.projection?.extraDebtReserveFen == held)
            let due = try await store.snapshot(on: day(20))
            #expect(due.plan.projection?.dueFen == 120_000 && due.plan.projection?.extraDebtReserveFen == 0)
            #expect(due.plan.projection?.discretionaryFen == 380_000)

            let first = try await store.repay(statementID: bill, from: bank, amountFen: 40_000, date: day(11))
            let partial = try await store.snapshot(on: day(11))
            #expect(partial.cashFen == 460_000 && partial.creditDebtFen == 80_000)
            #expect(partial.todayExpenseFen == 0 && partial.plan.wishesFen == 0)
            #expect(partial.plan.projection?.extraDebtReserveFen == held - 40_000)
            #expect(partial.plan.projection?.discretionaryFen == 500_000 - held)

            let bought = try #require(partial.wishes.first)
            await #expect(throws: WishError.repaymentUsed) { try await store.unlinkWish(bought) }
            #expect(try await store.snapshot().wishes.first == bought)
            let last = try await store.repay(statementID: bill, from: bank, amountFen: 80_000, date: day(12))
            let paid = try await store.snapshot(on: day(12))
            #expect(paid.cashFen == 380_000 && paid.creditDebtFen == 0)
            #expect(paid.todayExpenseFen == 0 && paid.plan.projection?.extraDebtReserveFen == 0)
            #expect(paid.plan.projection?.discretionaryFen == 380_000)
            #expect(paid.wishes.first?.status == .achieved && paid.wishes.first?.reservedFen == 0)

            try await store.reverse(transactionID: last)
            let reopened = try await store.snapshot(on: day(12))
            #expect(reopened.cashFen == 460_000 && reopened.creditDebtFen == 80_000)
            #expect(reopened.plan.projection?.extraDebtReserveFen == held - 40_000)
            try await store.reverse(transactionID: first)
            let unpaid = try await store.snapshot(on: start)
            #expect(unpaid.cashFen == 500_000 && unpaid.creditDebtFen == 120_000)
            #expect(unpaid.todayExpenseFen == 120_000 && unpaid.plan.wishesFen == 0)
            #expect(unpaid.plan.projection?.extraDebtReserveFen == held)
            #expect(unpaid.wishes.first?.purchaseID == expense)
        }
    }

    @Test(arguments: [AccountKind.payLater, .creditCard])
    func reversingDiscountedUnbilledPurchaseRestoresTheFullOriginalSavings(_ kind: AccountKind) async throws {
        try await withCredit(kind) { store, _, card in
            try await store.savePlanning(.init(cadence: .monthly(20), reserveFutureCredit: false))
            let wish = try await fundedWish(store, saved: 100_000)
            let expense = try await store.recordWishPurchase(wish, from: card, amountFen: 75_000, date: day(1))
            let bought = try await store.snapshot(on: day(1))
            #expect(bought.plan.wishesFen == 0 && bought.creditDebtFen == 75_000)
            #expect(bought.wishes.first?.convertedFen == 75_000)
            #expect(bought.plan.projection?.extraDebtReserveFen == 75_000)
            #expect(bought.plan.projection?.discretionaryFen == 425_000)
            let undo = UUID()
            for _ in 0..<2 { try await store.reverse(transactionID: expense, requestID: undo) }
            let restored = try await store.snapshot(on: day(1))
            let goal = try #require(restored.wishes.first)
            #expect(goal.id == wish.id && goal.status == .saving && goal.purchaseID == nil)
            #expect(goal.reservedFen == 100_000 && restored.plan.wishesFen == 100_000)
            #expect(restored.cashFen == 500_000 && restored.creditDebtFen == 0)
            #expect(restored.todayExpenseFen == 0 && restored.entries.first?.isReversed == true)
            #expect(restored.plan.payments.isEmpty && restored.plan.projection?.extraDebtReserveFen == 0)
            #expect(restored.plan.projection?.discretionaryFen == 400_000)
        }
    }

    @Test(arguments: [40_000, 120_000] as [Int64])
    func linkingAnExistingStatementProtectsOnlyTheRemainingPrincipal(_ repayment: Int64) async throws {
        try await withCredit(.creditCard) { store, bank, card in
            let wish = try await fundedWish(store, saved: 100_000)
            let expense = try await store.record(
                .init(kind: .expense, amountFen: 120_000, accountID: card), date: day(1))
            let bill = try await store.closeStatement(accountID: card, closesOn: day(10), dueOn: day(20))
            try await store.repay(statementID: bill, from: bank, amountFen: repayment, date: day(11))
            let before = try await store.snapshot()
            try await store.linkWish(wish, to: expense)
            let linked = try await store.snapshot()
            let achieved = try #require(linked.wishes.first)
            #expect(achieved.releasedFen == 100_000 && achieved.convertedFen == 120_000 - repayment)
            #expect(before.cashFen == linked.cashFen && before.creditDebtFen == linked.creditDebtFen)
            #expect(linked.entries.count == 2 && linked.plan.wishesFen == 0)
            try await store.unlinkWish(achieved)
            let restored = try await store.snapshot()
            #expect(restored.plan.wishesFen == 100_000 && restored.creditDebtFen == before.creditDebtFen)
            #expect(restored.plan.projection?.discretionaryFen == before.plan.projection?.discretionaryFen)
        }
    }

    @Test(arguments: [AccountKind.payLater, .creditCard])
    func rejectedPurchaseLeavesSavingsAndRequestAvailable(_ kind: AccountKind) async throws {
        try await withCredit(kind, limit: 90_000) { store, _, card in
            let wish = try await fundedWish(store, saved: 60_000)
            let key = UUID()
            await #expect(throws: CreditError.overLimit) {
                try await store.recordWishPurchase(wish, from: card, amountFen: 120_000, requestID: key)
            }
            let failed = try await store.snapshot()
            #expect(failed.wishes == [wish] && failed.plan.wishesFen == 60_000)
            #expect(failed.entries.isEmpty && failed.creditDebtFen == 0)
            #expect(failed.plan.projection?.discretionaryFen == 440_000)
            let expense = try await store.recordWishPurchase(wish, from: card, amountFen: 90_000, requestID: key)
            let retried = try await store.snapshot()
            #expect(retried.entries.map(\.id) == [expense] && retried.wishes.first?.purchaseID == expense)
            #expect(retried.plan.wishesFen == 0 && retried.creditDebtFen == 90_000)
            #expect(retried.plan.projection?.discretionaryFen == 410_000)
        }
    }
}
