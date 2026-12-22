import Foundation
import GRDB
import Testing

@testable import folio

struct FundTests {
    private func day(_ index: Int) throws -> Date {
        try #require(CreditCycle.date(String(format: "2025-01-%02d", index)))
    }

    @Test func releasingOrSettlingAReservationMovesCashOnlyOnce() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let initial = try await store.snapshot()
            let bank = try #require(initial.accounts.first?.id)
            let id = try await store.trackFunds(
                kind: .preauthorization, accountID: bank, merchant: "酒店", amountFen: 50_000,
                expectedOn: "2025-01-03", date: day(2))
            try await store.updateFund(id: id, action: .processing, date: day(3))
            let held = try await store.snapshot(on: day(4))
            #expect(held.accounts.first?.balanceFen == 500_000 && held.cashFen == 450_000)
            #expect(held.fundItems.first?.isOverdue(on: "2025-01-04") == true && held.entries.isEmpty)
            let request = UUID()
            let charge = try await store.settleFund(id: id, amountFen: 37_000, requestID: request, date: day(4))
            let retry = try await store.settleFund(id: id, amountFen: 37_000, requestID: request, date: day(4))
            #expect(charge == retry)
            let settled = try await store.snapshot(on: day(4))
            #expect(settled.cashFen == 463_000 && settled.todayExpenseFen == 37_000)
            #expect(settled.accounts.first?.heldFen == 0 && settled.fundItems.first?.isOpen == false)
            try await store.reverse(transactionID: charge)
            let undone = try await store.snapshot()
            #expect(undone.cashFen == 450_000 && undone.fundItems.first?.isOpen == true)
            try await store.updateFund(id: id, action: .released)
            let released = try await store.snapshot()
            #expect(released.cashFen == 500_000 && released.accounts.first?.heldFen == 0)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func paidDepositsAreRecoverableAndOnlyTheRetainedPartIsSpending() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let initial = try await store.snapshot()
            let bank = try #require(initial.accounts.first?.id)
            let id = try await store.trackFunds(
                kind: .deposit, accountID: bank, merchant: "租车押金", amountFen: 30_000, date: day(2))
            let held = try await store.snapshot(on: day(2))
            #expect(held.cashFen == 470_000 && held.netFundsFen == 500_000 && held.paidDepositFen == 30_000)
            #expect(held.accounts.first?.heldFen == 0 && held.entries.isEmpty && held.todayExpenseFen == 0)
            let penalty = try await store.settleFund(id: id, amountFen: 4_000, date: day(3))
            let final = try await store.snapshot(on: day(3))
            #expect(final.entries.count == 1 && final.todayExpenseFen == 4_000 && final.paidDepositFen == 0)
            #expect(final.cashFen == 496_000 && final.netFundsFen == 496_000)
            try await store.reverse(transactionID: penalty)
            let restored = try await store.snapshot()
            #expect(restored.cashFen == 470_000 && restored.paidDepositFen == 30_000)
            try await store.updateFund(id: id, action: .released)
            let returned = try await store.snapshot()
            #expect(returned.cashFen == 500_000 && returned.entries.filter { !$0.isReversed }.isEmpty)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func incomeAndPartialRefundsOnlyCountWhenReceived() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let initial = try await store.snapshot()
            let bank = try #require(initial.accounts.first?.id)
            let income = try await store.trackFunds(
                kind: .income, accountID: bank, merchant: "补贴", amountFen: 2_000, date: day(2))
            let purchase = try await store.record(
                .init(kind: .expense, amountFen: 10_000, accountID: bank), date: day(2))
            let refund = try await store.trackFunds(
                kind: .refund, accountID: bank, merchant: "退货", amountFen: 6_000, expenseID: purchase, date: day(3))
            try await store.updateFund(id: refund, action: .processing, date: day(3))
            let pending = try await store.snapshot(on: day(2))
            #expect(pending.cashFen == 490_000 && pending.todayExpenseFen == 10_000)
            await #expect(throws: FundError.self) { try await store.reverse(transactionID: purchase) }
            let entry = try await store.record(.init(kind: .income, amountFen: 2_000, accountID: bank), date: day(3))
            try await store.settleFund(id: income, amountFen: 2_000, existingEntryID: entry)
            try await store.settleFund(id: refund, amountFen: 1_500, date: day(4))
            await #expect(throws: FundError.self) {
                try await store.settleFund(id: refund, amountFen: 5_000, date: day(5))
            }
            let last = try await store.settleFund(id: refund, amountFen: 4_500, date: day(5))
            let done = try await store.snapshot(on: day(2))
            #expect(
                done.cashFen == 498_000 && done.todayExpenseFen == 4_000 && !done.fundItems.contains(where: \.isOpen))
            try await store.reverse(transactionID: last)
            let partial = try await store.snapshot(on: day(2))
            #expect(partial.cashFen == 493_500 && partial.todayExpenseFen == 8_500)
            #expect(partial.fundItems.first { $0.id == refund }?.remainingFen == 4_500)
            try await store.updateFund(id: refund, action: .failed)
            let closed = try await store.snapshot()
            #expect(closed.cashFen == 493_500 && !closed.fundItems.contains(where: \.isOpen))
        }
    }

    @Test func creditAuthorizationReservesCapacityAndConfirmedChargesReplaceTheEstimate() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let initial = try await store.snapshot()
            let bank = try #require(initial.accounts.first?.id)
            let card = try await store.addCreditAccount(
                name: "信用卡", kind: .creditCard, limitFen: 10_000, statementDay: 10, paymentDay: 20,
                payFromID: bank, date: day(1))
            let id = try await store.trackFunds(
                kind: .preauthorization, accountID: card, merchant: "酒店", amountFen: 10_000, date: day(2))
            let held = try await store.snapshot(on: day(3))
            #expect(held.creditAccounts.first?.purchaseCapacityFen == 0 && held.creditDebtFen == 0)
            #expect(held.plan.projection?.discretionaryFen == 500_000)
            try await store.updateFund(id: id, action: .processing, date: day(3))
            let processing = try await store.snapshot(on: day(3))
            #expect(processing.plan.projection?.discretionaryFen == 490_000 && processing.creditDebtFen == 0)
            let charge = try await store.settleFund(id: id, amountFen: 9_000, date: day(4))
            let paid = try await store.snapshot(on: day(4))
            #expect(paid.creditDebtFen == 9_000 && paid.plan.projection?.discretionaryFen == 491_000)
            #expect(paid.creditAccounts.first?.purchaseCapacityFen == 1_000 && paid.cashFen == 500_000)
            try await store.trackFunds(
                kind: .refund, accountID: card, merchant: "酒店", amountFen: 3_000, expenseID: charge, date: day(5))
            try await store.refund(expenseID: charge, amountFen: 3_000, date: day(6))
            let returned = try await store.snapshot(on: day(4))
            #expect(returned.creditDebtFen == 6_000 && returned.plan.projection?.discretionaryFen == 494_000)
            #expect(!returned.fundItems.contains(where: \.isOpen) && returned.todayExpenseFen == 6_000)
        }
    }
}
