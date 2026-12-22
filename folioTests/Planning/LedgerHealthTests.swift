import Foundation
import Testing

@testable import folio

struct LedgerHealthTests {
    @Test func aDifferenceAndItsDuplicateLeadDisappearAfterUndo() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let when = try #require(CreditCycle.date("2025-01-03"))
            let account = try #require(try await store.snapshot(on: when).accounts.first?.id)
            let draft = EntryDraft(kind: .expense, amountFen: 1000, accountID: account, memo: "街角早餐店")
            try await store.record(draft, date: when.addingTimeInterval(-86400))
            try await store.record(draft, date: when)
            let duplicate = try await store.record(draft, date: when)
            try await store.recordBalanceCheck(
                accountID: account, observedFen: 498_000, expectedLedgerFen: 497_000,
                date: when.addingTimeInterval(60))
            let before = LedgerHealth(snapshot: try await store.snapshot(on: when))
            #expect(before.issues.map(\.kind) == [.difference])
            #expect(before.reminders.map(\.kind) == [.duplicate])
            try await store.reverse(transactionID: duplicate, date: when.addingTimeInterval(120))
            let after = LedgerHealth(snapshot: try await store.snapshot(on: when))
            #expect(after.count == 0)
        }
    }

    @Test func onlyTheUnsettledPortionOfAnOverdueRefundNeedsReview() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let when = try #require(CreditCycle.date("2025-01-03"))
            let today = try #require(CreditCycle.date("2025-01-07"))
            let account = try #require(try await store.snapshot(on: when).accounts.first?.id)
            let expense = try await store.record(.init(kind: .expense, amountFen: 1200, accountID: account), date: when)
            let item = try await store.trackFunds(
                kind: .refund, accountID: account, merchant: "早餐店", amountFen: 900,
                expenseID: expense, expectedOn: "2025-01-05", date: when)
            try await store.settleFund(id: item, amountFen: 300, date: today)
            let partial = LedgerHealth(snapshot: try await store.snapshot(on: today))
            #expect(partial.issues.isEmpty && partial.reminders.map(\.kind) == [.fund])
            #expect(partial.reminders.first?.detail.contains(Yuan.format(600)) == true)
            try await store.settleFund(id: item, amountFen: 600, date: today)
            let settled = LedgerHealth(snapshot: try await store.snapshot(on: today))
            #expect(settled.count == 0)
        }
    }
}
