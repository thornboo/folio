import Foundation
import Testing

@testable import folio

struct ManualEntryDraftTests {
    private func draft(_ workspace: AgentWorkspace, account: String, bill: PlannedBill? = nil) -> ManualEntryDraft {
        ManualEntryDraft(
            binding: workspace.binding, request: UUID(), kind: "expense", expression: "10+6.8",
            accountID: account, destinationID: "", category: "餐饮", channel: "支付宝", memo: "云朵咖啡",
            date: .now, bill: bill)
    }

    @Test func relaunchAndRepeatedSaveKeepOneCharge() async throws {
        try await AgentTestLedger.withLedger { ledger, url in
            let initial = try await ledger.snapshot()
            let workspace = try await AgentWorkspace.current(beside: url)
            let original = draft(workspace, account: try #require(initial.accounts.first?.id))
            try await original.persist(in: workspace)
            let reopened = try await AgentWorkspace.current(beside: url)
            let saved = try #require(await ManualEntryDraft.pending(in: reopened, snapshot: initial))
            #expect(saved == original)
            let amount = try #require(AmountKeypadEngine(restoring: saved.expression).evaluatedFen)
            let input = EntryDraft(
                kind: .expense, amountFen: amount, accountID: saved.accountID,
                channel: saved.channel, memo: saved.memo, category: saved.category)
            async let first = ledger.record(input, requestID: saved.request, date: saved.date)
            async let second = ledger.record(input, requestID: saved.request, date: saved.date)
            let ids = try await [first, second]
            #expect(ids == [original.request.uuidString, original.request.uuidString])
            // Simulate termination after the SQLite commit and before removing the draft.
            let posted = try await ledger.snapshot()
            #expect(posted.entries.count == 1 && posted.cashFen == 498_320)
            #expect(await ManualEntryDraft.pending(in: reopened, snapshot: posted) == nil)
            #expect(await ManualEntryDraft.pending(in: reopened, snapshot: initial) == nil)
        }
    }

    @Test func aSettledBillCannotReappearAsAnOrdinaryExpense() async throws {
        try await AgentTestLedger.withLedger { ledger, url in
            let account = try #require(try await ledger.snapshot().accounts.first?.id)
            try await ledger.addBill(name: "月费", amountFen: 1680, dueOn: BusinessDay.local(.now), accountID: account)
            let before = try await ledger.snapshot()
            let bill = try #require(before.plan.bills.first)
            let workspace = try await AgentWorkspace.current(beside: url)
            let originalDraft = draft(workspace, account: account, bill: bill)
            try await originalDraft.persist(in: workspace)
            try await ledger.payBill(bill, from: account)
            let after = try await ledger.snapshot()
            let saved = try #require(await ManualEntryDraft.pending(in: workspace, snapshot: after))
            #expect(saved.canResume(in: before) && !saved.canResume(in: after))
            let original = try #require(saved.bill)
            await #expect(throws: PlanningError.staleBill) {
                _ = try await ledger.payBill(original, from: account, requestID: saved.request)
            }
            #expect(try await ledger.snapshot().cashFen == 498_320)
        }
    }

    @Test func anotherSheetOrLedgerCannotReuseTheDraft() async throws {
        try await AgentTestLedger.withLedger { ledger, url in
            let snapshot = try await ledger.snapshot()
            let account = try #require(snapshot.accounts.first?.id)
            let workspace = try await AgentWorkspace.current(beside: url)
            let first = draft(workspace, account: account)
            let other = draft(workspace, account: account)
            try await first.persist(in: workspace)
            #expect(try await other.persist(in: workspace) == false)
            await other.remove(in: workspace)
            #expect(await ManualEntryDraft.pending(in: workspace, snapshot: snapshot) == first)
            await first.remove(in: workspace)
            #expect(await ManualEntryDraft.pending(in: workspace, snapshot: snapshot) == nil)
            try await first.persist(in: workspace)
            try await AgentWorkspace.invalidate(beside: url)
            #expect(await ManualEntryDraft.pending(in: workspace, snapshot: snapshot) == nil)
            let replacement = try await AgentWorkspace.current(beside: url)
            await #expect(throws: ImportError.stale) { _ = try await first.persist(in: workspace) }
            await #expect(throws: ImportError.stale) { _ = try await first.persist(in: replacement) }
            #expect(await ManualEntryDraft.pending(in: replacement, snapshot: snapshot) == nil)
        }
    }
}
