import Foundation
import Testing

@testable import folio

struct SavingsTests {
    private func withLedger(_ body: (LedgerStore, String, String, String) async throws -> Void) async throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + "/ledger.sqlite")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = try await LedgerStore.open(at: file)
        let wage = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000)
        let bank = try await store.addAccount(name: "储蓄卡", kind: .bank, openingFen: 0)
        try await store.savePlanning(.init(emergencyFen: 300_000))
        let id = try await store.addSavingsGoal(.init(name: "长期储蓄"))
        try await body(store, wage, bank, id)
        try await store.close()
    }

    private func goal(_ store: LedgerStore, _ id: String) async throws -> SavingsGoal {
        let state = try await store.snapshot()
        return try #require(state.savings.goals.first { $0.id == id })
    }

    @Test(arguments: [true, false])
    func eitherOrderProtectsTheSameMoneyOnlyOnce(reserveFirst: Bool) async throws {
        try await withLedger { store, wage, bank, id in
            let original = try await goal(store, id)
            if reserveFirst {
                try await store.applySavings(.reserve(accountID: wage, amountFen: 50_000), to: original)
                let reserved = try await store.snapshot()
                #expect(reserved.cashFen == 500_000 && reserved.entries.isEmpty)
                #expect(reserved.accounts.first?.balanceFen == 500_000)
                #expect(reserved.plan.projection?.discretionaryFen == 150_000)
            }
            let transfer = try await store.record(
                .init(kind: .transfer, amountFen: 50_000, accountID: wage, destinationID: bank))
            let posted = try await store.snapshot()
            #expect(posted.plan.projection?.discretionaryFen == (reserveFirst ? 150_000 : 200_000))
            let current = try #require(posted.savings.goals.first)
            let link = SavingsMovement.transfer(
                entryID: transfer, amountFen: 50_000, movedFen: reserveFirst ? 50_000 : 0)
            let request = UUID()
            try await store.applySavings(link, to: current, requestID: request)
            try await store.applySavings(link, to: current, requestID: request)
            let saved = try await store.snapshot()
            #expect(saved.cashFen == 500_000 && saved.plan.projection?.projectedCashFen == 500_000)
            #expect(saved.accounts.map(\.balanceFen) == [450_000, 50_000])
            #expect(saved.savings.totalFen == 50_000 && saved.savings.monthlyNetFen == 50_000)
            #expect(saved.savings.goals.first?.positions == [bank: 50_000])
            #expect(saved.plan.savingsFen == 50_000 && saved.plan.projection?.discretionaryFen == 150_000)
            #expect(saved.entries.count == 1 && saved.entries.first?.savingsLinkedFen == 50_000)
            #expect(saved.todayExpenseFen == 0 && saved.savings.monthlyIncomeFen == 0)
            #expect(try saved.plan.simulate(amountFen: 10_000).projection.discretionaryFen == 140_000)
            let updated = try #require(saved.savings.goals.first)
            #expect(saved.savings.transfers(for: updated, in: saved).isEmpty)
            await #expect(throws: SavingsError.invalidTransfer) { try await store.applySavings(link, to: updated) }
            let returned = try await store.record(
                .init(kind: .transfer, amountFen: 10_000, accountID: bank, destinationID: wage))
            #expect(try await store.snapshot().savings.totalFen == 50_000)
            try await store.applySavings(
                .withdraw(accountID: bank, amountFen: 10_000, transferID: returned), to: updated)
            let after = try await store.snapshot()
            #expect(after.accounts.map(\.balanceFen) == [460_000, 40_000])
            #expect(after.savings.totalFen == 40_000 && after.savings.monthlyNetFen == 40_000)
            #expect(after.savings.monthlyIncomeFen == 0 && after.todayExpenseFen == 0)
            #expect(after.cashFen == 500_000 && after.plan.projection?.discretionaryFen == 160_000)
        }
    }

    @Test func mixedTransferSharesOnlyTheUnassignedRemainder() async throws {
        try await withLedger { store, wage, bank, id in
            try await store.applySavings(.reserve(accountID: wage, amountFen: 50_000), to: goal(store, id))
            let tx = try await store.record(
                .init(kind: .transfer, amountFen: 80_000, accountID: wage, destinationID: bank))
            let reserved = try await goal(store, id)
            let request = UUID()
            await #expect(throws: SavingsError.allocationChanged) {
                try await store.applySavings(
                    .transfer(entryID: tx, amountFen: 70_000, movedFen: 0), to: reserved, requestID: request)
            }
            try await store.applySavings(
                .transfer(entryID: tx, amountFen: 70_000, movedFen: 50_000), to: reserved, requestID: request)
            let after = try await store.snapshot()
            #expect(after.savings.totalFen == 70_000 && after.savings.monthlyNetFen == 70_000)
            #expect(after.plan.projection?.discretionaryFen == 130_000)
            #expect(after.entries.first?.unassignedTransferFen == 10_000)
            let second = try await store.addSavingsGoal(.init(name: "旅行"))
            let other = try await goal(store, second)
            await #expect(throws: SavingsError.invalidTransfer) {
                try await store.applySavings(.transfer(entryID: tx, amountFen: 10_001, movedFen: 0), to: other)
            }
            try await store.applySavings(.transfer(entryID: tx, amountFen: 10_000, movedFen: 0), to: other)
            let split = try await store.snapshot()
            #expect(split.entries.count == 1 && split.entries.first?.unassignedTransferFen == 0)
            #expect(split.savings.reservedFen(in: bank) == 80_000 && split.savings.totalFen == 80_000)
            #expect(split.plan.projection?.discretionaryFen == 120_000)
        }
    }

    @Test func unlinkKeepsTheTransferAndCannotOrphanLaterWithdrawals() async throws {
        try await withLedger { store, wage, bank, id in
            try await store.applySavings(.reserve(accountID: wage, amountFen: 50_000), to: goal(store, id))
            let tx = try await store.record(
                .init(kind: .transfer, amountFen: 50_000, accountID: wage, destinationID: bank))
            try await store.applySavings(
                .transfer(entryID: tx, amountFen: 50_000, movedFen: 50_000), to: goal(store, id))
            let posted = try await store.snapshot()
            let entry = try #require(posted.entries.first)
            #expect(!entry.canFullEdit(sources: []))
            await #expect(throws: SavingsError.linked) { try await store.reverse(transactionID: tx) }
            await #expect(throws: SavingsError.linked) {
                try await store.updateEntry(
                    id: tx, to: .init(kind: .transfer, amountFen: 1, accountID: wage, destinationID: bank),
                    date: Date())
            }
            let moved = try await goal(store, id)
            let link = try #require(moved.events.first)
            try await store.applySavings(.withdraw(accountID: bank, amountFen: 10_000, transferID: nil), to: moved)
            let used = try await goal(store, id)
            #expect(!used.canUndo(link))
            await #expect(throws: SavingsError.dependent) { try await store.undoSavings(link, in: used) }
            let release = try #require(used.events.first)
            try await store.undoSavings(release, in: used)
            let restored = try await goal(store, id)
            let request = UUID()
            try await store.undoSavings(link, in: restored, requestID: request)
            try await store.undoSavings(link, in: restored, requestID: request)
            await #expect(throws: SavingsError.stale) { try await store.undoSavings(link, in: restored) }
            let detached = try await store.snapshot()
            #expect(detached.accounts.map(\.balanceFen) == [450_000, 50_000])
            #expect(detached.savings.goals.first?.positions == [wage: 50_000])
            #expect(detached.plan.projection?.discretionaryFen == 150_000)
            #expect(detached.entries.first?.canFullEdit(sources: []) == true)
            try await store.reverse(transactionID: tx)
            let undone = try await store.snapshot()
            #expect(undone.accounts.map(\.balanceFen) == [500_000, 0])
            #expect(undone.savings.totalFen == 50_000 && undone.plan.projection?.discretionaryFen == 150_000)
        }
    }
}
