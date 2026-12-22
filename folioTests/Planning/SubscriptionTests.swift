import Foundation
import Testing

@testable import folio

struct SubscriptionTests {
    @Test func repeatedPurchasesNeedConfirmationAndFollowTheNextUnpaidDate() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let review = try #require(CreditCycle.date("2025-04-27"))
            let initial = try await store.snapshot(on: review)
            let bank = try #require(initial.accounts.first?.id)
            for day in ["2025-01-31", "2025-02-28", "2025-03-31"] {
                let date = try #require(CreditCycle.date(day))
                try await store.record(.init(kind: .expense, amountFen: 900, accountID: bank, memo: "音乐会员"), date: date)
            }
            let preview = try await store.snapshot(on: review)
            let proposal = try #require(preview.subscriptionCandidates.first)
            #expect(proposal.dueOn == "2025-04-30" && proposal.anchorDay == 31)
            #expect(preview.plan.bills.isEmpty && preview.subscriptions.isEmpty)
            try await store.trackSubscription(
                name: proposal.name, amountFen: proposal.amountFen, firstDueOn: proposal.dueOn, accountID: bank,
                recurrence: proposal.recurrence, anchorDay: proposal.anchorDay, autoRenew: true, reminderDays: 3)
            let tracked = try await store.snapshot(on: review)
            #expect(tracked.subscriptionCandidates.isEmpty && tracked.subscriptionDueCount == 1)
            #expect(tracked.cashFen == preview.cashFen && tracked.plan.fixedPaymentsFen == 900)
            await #expect(throws: PlanningError.duplicateRenewal) {
                try await store.addBill(
                    name: "音乐会员", amountFen: 900, dueOn: "2025-05-31", accountID: bank, recurrence: .monthly)
            }
            let first = try #require(tracked.activeSubscriptions.first?.nextBill)
            try await store.cancelBill(first)
            let skipped = try await store.snapshot(on: review)
            let next = try #require(skipped.activeSubscriptions.first?.nextBill)
            #expect(next.dueOn == "2025-05-31" && skipped.subscriptionDueCount == 0)
            try await store.payBill(next, from: bank, date: review)
            let paid = try await store.snapshot(on: review)
            let june = try #require(paid.activeSubscriptions.first?.nextBill)
            #expect(june.dueOn == "2025-06-30" && paid.entries.count == 4)
            try await store.cancelBill(june, stopRepeating: true)
            let stopped = try await store.snapshot(on: review)
            #expect(stopped.activeSubscriptions.isEmpty && stopped.subscriptionCandidates.isEmpty)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func claimingRetryingAndStoppingNeverDuplicateOrSettleTheBill() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let today = BusinessDay.local(Date())
            let root = try await store.addBill(name: "月刊", amountFen: 800, dueOn: today, recurrence: .monthly)
            let before = try await store.snapshot()
            let key = UUID()
            for _ in 0..<2 {
                let id = try await store.trackSubscription(
                    name: "月刊", amountFen: 800, firstDueOn: today, autoRenew: true, reminderDays: 1, requestID: key)
                #expect(id == root)
            }
            let tracked = try await store.snapshot()
            let item = try #require(tracked.activeSubscriptions.first)
            #expect(tracked.plan.bills == before.plan.bills && tracked.activeSubscriptions.count == 1)
            try await store.changeSubscription(item, to: .settings(autoRenew: false, reminderDays: 0))
            await #expect(throws: PlanningError.staleBill) {
                try await store.changeSubscription(item, to: .stop(stopBills: true))
            }
            let updated = try await store.snapshot()
            let fresh = try #require(updated.activeSubscriptions.first)
            #expect(!fresh.autoRenew && fresh.reminderOn == today)
            try await store.changeSubscription(fresh, to: .stop(stopBills: false))
            let paused = try await store.snapshot()
            #expect(paused.activeSubscriptions.isEmpty && paused.plan.bills == before.plan.bills)
            let bill = try #require(paused.availableSubscriptionBills.first)
            try await store.trackSubscription(
                name: bill.name, amountFen: bill.amountFen, firstDueOn: bill.dueOn,
                existing: bill, autoRenew: false, reminderDays: 2)
            let resumed = try await store.snapshot()
            let active = try #require(resumed.activeSubscriptions.first)
            try await store.changeSubscription(active, to: .stop(stopBills: true))
            let ended = try await store.snapshot()
            #expect(ended.plan.bills.isEmpty && ended.activeSubscriptions.isEmpty && ended.entries.isEmpty)
            try await store.trackSubscription(
                name: "月刊", amountFen: 800, firstDueOn: today, autoRenew: true, reminderDays: 3)
            let restarted = try await store.snapshot()
            #expect(
                restarted.activeSubscriptions.count == 1
                    && restarted.plan.fixedPaymentsFen == before.plan.fixedPaymentsFen)
            let itemToPay = try #require(restarted.activeSubscriptions.first)
            let bank = try #require(restarted.accounts.first?.id)
            let billToPay = try #require(itemToPay.nextBill)
            try await store.payBill(billToPay, from: bank)
            let paid = try await store.snapshot()
            #expect(paid.plan.projection?.discretionaryFen == restarted.plan.projection?.discretionaryFen)
            let current = try #require(paid.activeSubscriptions.first)
            let due = try #require(current.nextBill?.dueOn)
            await #expect(throws: PlanningError.staleBill) {
                try await store.trackSubscription(
                    name: "月刊", amountFen: 950, firstDueOn: due, replacing: itemToPay,
                    autoRenew: true, reminderDays: 3)
            }
            try await store.trackSubscription(
                name: "月刊", amountFen: 950, firstDueOn: due, accountID: bank, replacing: current,
                autoRenew: true, reminderDays: 3)
            let changed = try await store.snapshot()
            #expect(changed.activeSubscriptions.count == 1 && changed.activeSubscriptions.first?.amountFen == 950)
            #expect(changed.plan.bills.filter { $0.dueOn == due }.map(\.amountFen) == [950])
            #expect(changed.entries.map(\.amountFen) == [800] && changed.cashFen == paid.cashFen)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }
}
