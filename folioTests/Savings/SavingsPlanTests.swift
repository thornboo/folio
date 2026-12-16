import Foundation
import Testing

@testable import folio

struct SavingsPlanTests {
    private func withStore(_ body: (LedgerStore, String, String) async throws -> Void) async throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + "/ledger.sqlite")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = try await LedgerStore.open(at: file)
        let day = try #require(CreditCycle.date("2024-01-01"))
        let wage = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000, date: day)
        let other = try await store.addAccount(name: "另一张卡", kind: .bank, openingFen: 0, date: day)
        try await body(store, wage, other)
        try await store.close()
    }

    @Test func oldMoneyCarriesOverAndAWithdrawalCanMakeThisMonthNegative() async throws {
        try await withStore { store, wage, other in
            let lastMonth = try #require(Calendar.current.date(byAdding: .month, value: -1, to: Date()))
            try await store.addSavingsGoal(.init(name: "旅行"))
            let first = try #require(try await store.snapshot().savings.goals.first)
            try await store.applySavings(.reserve(accountID: wage, amountFen: 50_000), to: first, date: lastMonth)
            let current = try await store.snapshot()
            #expect(current.savings.monthlyNetFen == 0 && current.savings.totalFen == 50_000)
            let tx = try await store.record(
                .init(kind: .transfer, amountFen: 20_000, accountID: wage, destinationID: other))
            let reserved = try #require(current.savings.goals.first)
            try await store.applySavings(.transfer(entryID: tx, amountFen: 20_000, movedFen: 20_000), to: reserved)
            let moved = try #require(try await store.snapshot().savings.goals.first)
            #expect(moved.positions == [wage: 30_000, other: 20_000] && moved.monthlyNetFen == 0)
            try await store.applySavings(.withdraw(accountID: other, amountFen: 10_000, transferID: nil), to: moved)
            let final = try await store.snapshot()
            #expect(final.savings.monthlyNetFen == -10_000 && final.savings.totalFen == 40_000)
            #expect(final.plan.projection?.discretionaryFen == 460_000)
            #expect(final.entries.count == 1 && final.todayExpenseFen == 0 && final.savings.monthlyIncomeFen == 0)
        }
    }

    @Test func percentageUsesPostedIncomeAndSuggestionsNeverSpendTheSameRoomTwice() async throws {
        try await withStore { store, wage, other in
            try await store.addSavingsGoal(.init(name: "先存", incomePercent: 25))
            try await store.addSavingsGoal(.init(name: "再存", monthlyFen: 40_000))
            let payment = try await store.record(.init(kind: .income, amountFen: 100_003, accountID: wage))
            try await store.record(.init(kind: .transfer, amountFen: 30_000, accountID: wage, destinationID: other))
            let initial = try await store.snapshot()
            let first = try #require(initial.savings.goals.last)
            let next = try #require(initial.savings.goals.first)
            #expect(initial.savings.monthlyIncomeFen == 100_003)
            #expect(initial.savings.suggestionFen(for: first, in: initial.plan) == nil)
            try await store.savePlanning(.init(emergencyFen: 520_003, dailyFloorFen: 1_000))
            let planned = try await store.snapshot()
            #expect(planned.plan.projection?.availableToAllocateFen == 50_000)
            #expect(planned.savings.suggestionFen(for: first, in: planned.plan) == 25_000)
            #expect(planned.savings.suggestionFen(for: next, in: planned.plan) == 25_000)
            #expect(planned.savings.totalFen == 0)
            try await store.applySavings(.reserve(accountID: wage, amountFen: 20_000), to: first)
            let partial = try await store.snapshot()
            let funded = try #require(partial.savings.goals.last)
            #expect(partial.savings.suggestionFen(for: funded, in: partial.plan) == 5_000)
            var paused = funded.draft
            paused.paused = true
            try await store.editSavingsGoal(funded, to: paused)
            let stopped = try await store.snapshot()
            let manual = try #require(stopped.savings.goals.last)
            #expect(manual.reservedFen == 20_000 && stopped.savings.suggestionFen(for: manual, in: stopped.plan) == nil)
            #expect(stopped.savings.suggestionFen(for: next, in: stopped.plan) == 30_000)
            try await store.applySavings(.reserve(accountID: wage, amountFen: 1), to: manual)
            try await store.reverse(transactionID: payment)
            let short = try await store.snapshot()
            #expect(short.savings.monthlyIncomeFen == 0 && short.savings.totalFen == 20_001)
            #expect(short.savings.suggestionFen(for: next, in: short.plan) == nil)
            let stillSaved = try #require(short.savings.goals.last)
            try await store.applySavings(.withdraw(accountID: wage, amountFen: 20_001, transferID: nil), to: stillSaved)
            #expect(try await store.snapshot().savings.totalFen == 0)
        }
    }

    @Test func sensitiveEditsAreIdempotentAndCannotSpendAnotherAccountsSavings() async throws {
        try await withStore { store, wage, other in
            for input in [
                SavingsDraft(name: " "), SavingsDraft(name: "长", targetFen: -1),
                SavingsDraft(name: "长", targetDay: "2027-02-29"), SavingsDraft(name: "长", monthlyFen: 0),
                SavingsDraft(name: "长", incomePercent: 101), SavingsDraft(name: "长", incomePercent: 0),
                SavingsDraft(name: "长", monthlyFen: 100, incomePercent: 10),
            ] {
                await #expect(throws: SavingsError.self) { try await store.addSavingsGoal(input) }
            }
            let id = UUID()
            let draft = SavingsDraft(name: "  周转  ", targetFen: 80_000, targetDay: "2032-02-29")
            let goalID = try await store.addSavingsGoal(draft, requestID: id)
            #expect(try await store.addSavingsGoal(draft, requestID: id) == goalID)
            let goal = try #require(try await store.snapshot().savings.goals.first)
            #expect(goal.draft.name == "周转")
            let request = UUID()
            await #expect(throws: SavingsError.insufficientBalance) {
                try await store.applySavings(.reserve(accountID: other, amountFen: 1), to: goal, requestID: request)
            }
            await #expect(throws: SavingsError.overTarget) {
                try await store.applySavings(.reserve(accountID: wage, amountFen: 80_001), to: goal, requestID: request)
            }
            try await store.applySavings(.reserve(accountID: wage, amountFen: 80_000), to: goal, requestID: request)
            await #expect(throws: LedgerError.mismatchedRetry) {
                try await store.applySavings(.reserve(accountID: wage, amountFen: 2), to: goal, requestID: request)
            }
            await #expect(throws: SavingsError.stale) {
                try await store.applySavings(.reserve(accountID: wage, amountFen: 1), to: goal)
            }
            let funded = try #require(try await store.snapshot().savings.goals.first)
            await #expect(throws: SavingsError.overReserved) {
                try await store.applySavings(.withdraw(accountID: other, amountFen: 1, transferID: nil), to: funded)
            }
            await #expect(throws: SavingsError.overTarget) {
                try await store.editSavingsGoal(funded, to: .init(name: "少", targetFen: 79_999))
            }
            let bill = try await store.record(.init(kind: .expense, amountFen: 50, accountID: wage))
            await #expect(throws: SavingsError.invalidTransfer) {
                try await store.applySavings(.transfer(entryID: bill, amountFen: 50, movedFen: 50), to: funded)
            }
            let tx = try await store.record(
                .init(kind: .transfer, amountFen: 80_000, accountID: wage, destinationID: other))
            try await store.reverse(transactionID: tx)
            await #expect(throws: SavingsError.invalidTransfer) {
                try await store.applySavings(.transfer(entryID: tx, amountFen: 80_000, movedFen: 80_000), to: funded)
            }
            #expect(try await store.snapshot().savings.goals.first == funded)
        }
    }

    @Test(arguments: [true, false])
    func undoCannotReclaimMoneyAlreadyUsedByAnotherPlan(sameAccount: Bool) async throws {
        try await withStore { store, wage, other in
            try await store.record(.init(kind: .transfer, amountFen: 250_000, accountID: wage, destinationID: other))
            try await store.addSavingsGoal(.init(name: "旅行"))
            let original = try #require(try await store.snapshot().savings.goals.first)
            try await store.applySavings(.reserve(accountID: wage, amountFen: 250_000), to: original)
            let funded = try #require(try await store.snapshot().savings.goals.first)
            try await store.applySavings(.withdraw(accountID: wage, amountFen: 250_000, transferID: nil), to: funded)
            let released = try #require(try await store.snapshot().savings.goals.first)
            let event = try #require(released.events.first)
            if sameAccount {
                try await store.addSavingsGoal(.init(name: "进修"))
                let second = try #require(try await store.snapshot().savings.goals.first)
                try await store.applySavings(.reserve(accountID: wage, amountFen: 250_000), to: second)
            } else {
                try await store.addWish(.init(name: "心愿", targetFen: 300_000))
                let wish = try #require(try await store.snapshot().wishes.first)
                try await store.adjustWish(wish, by: 300_000)
            }
            let request = UUID()
            await #expect(throws: sameAccount ? SavingsError.insufficientBalance : .insufficientRoom) {
                try await store.undoSavings(event, in: released, requestID: request)
            }
            let unchanged = try await store.snapshot()
            #expect(unchanged.savings.goals.last == released)
            if sameAccount {
                let second = try #require(unchanged.savings.goals.first)
                try await store.applySavings(
                    .withdraw(accountID: wage, amountFen: 250_000, transferID: nil), to: second)
            } else {
                try await store.adjustWish(try #require(unchanged.wishes.first), by: -50_000)
            }
            try await store.undoSavings(event, in: released, requestID: request)
            #expect(try await store.snapshot().savings.totalFen == 250_000)
        }
    }

    @Test func missingSourceFundsStayAvailableForTheOriginalGoal() async throws {
        try await withStore { store, wage, destination in
            try await store.addAccount(name: "其他现金", kind: .cash, openingFen: 500_000)
            try await store.addSavingsGoal(.init(name: "原目标"))
            let first = try #require(try await store.snapshot().savings.goals.first)
            try await store.applySavings(.reserve(accountID: wage, amountFen: 450_000), to: first)
            let tx = try await store.record(
                .init(kind: .transfer, amountFen: 500_000, accountID: wage, destinationID: destination))
            try await store.addSavingsGoal(.init(name: "另一目标"))
            let before = try await store.snapshot()
            let next = try #require(before.savings.goals.first)
            let original = try #require(before.savings.goals.last)
            await #expect(throws: SavingsError.otherSavings) {
                try await store.applySavings(.transfer(entryID: tx, amountFen: 50_001, movedFen: 0), to: next)
            }
            try await store.applySavings(.transfer(entryID: tx, amountFen: 50_000, movedFen: 0), to: next)
            try await store.applySavings(.transfer(entryID: tx, amountFen: 450_000, movedFen: 450_000), to: original)
            let after = try await store.snapshot()
            #expect(after.savings.reservedFen(in: destination) == 500_000 && after.savings.reservedFen(in: wage) == 0)
            #expect(after.plan.projection?.discretionaryFen == 500_000)
        }
    }

    @Test func fullyReturnedFundsCanBeDetachedWithoutUnlockingANewDeduction() async throws {
        try await withStore { store, wage, bank in
            try await store.addSavingsGoal(.init(name: "原目标"))
            let goal = try #require(try await store.snapshot().savings.goals.first)
            let transfer = try await store.record(
                .init(kind: .transfer, amountFen: 50_000, accountID: wage, destinationID: bank))
            try await store.applySavings(.transfer(entryID: transfer, amountFen: 50_000, movedFen: 0), to: goal)
            let funded = try #require(try await store.snapshot().savings.goals.first)
            let back = try await store.record(
                .init(kind: .transfer, amountFen: 50_000, accountID: bank, destinationID: wage))
            try await store.applySavings(.withdraw(accountID: bank, amountFen: 50_000, transferID: back), to: funded)
            let empty = try #require(try await store.snapshot().savings.goals.first)
            try await store.undoSavings(try #require(empty.events.first), in: empty)
            let restored = try await store.snapshot()
            #expect(restored.savings.totalFen == 50_000 && restored.accounts.last?.balanceFen == 0)
            let active = try #require(restored.savings.goals.first)
            try await store.applySavings(.transfer(entryID: back, amountFen: 50_000, movedFen: 50_000), to: active)
            let after = try await store.snapshot()
            #expect(after.savings.goals.first?.positions == [wage: 50_000])
            #expect(after.plan.projection?.discretionaryFen == 450_000)
        }
    }

    @Test func repeatedLargeTransfersNeverOverflowAnIntermediateAccountSum() async throws {
        try await withStore { store, wage, bank in
            let amount: Int64 = 5_000_000_000_000_000_000
            try await store.addAccount(name: "测试卡", kind: .bank, openingFen: amount)
            try await store.addSavingsGoal(.init(name: "金额边界"))
            let source = try #require(try await store.snapshot().accounts.last?.id)
            for card in [source, wage] {
                let first = try #require(try await store.snapshot().savings.goals.first)
                let tx = try await store.record(
                    .init(kind: .transfer, amountFen: amount, accountID: card, destinationID: bank))
                try await store.applySavings(.transfer(entryID: tx, amountFen: amount, movedFen: 0), to: first)
                let goal = try #require(try await store.snapshot().savings.goals.first)
                try await store.applySavings(.withdraw(accountID: bank, amountFen: amount, transferID: nil), to: goal)
                #expect(try await store.snapshot().savings.totalFen == 0)
                if card == source {
                    try await store.record(
                        .init(kind: .transfer, amountFen: amount, accountID: bank, destinationID: wage))
                }
            }
        }
    }

    @Test func wishesAndSavingsCompeteForOneBudgetAndPayerGapsDoNotDeductTwice() async throws {
        try await withStore { store, wage, other in
            try await store.addSavingsGoal(.init(name: "储蓄", monthlyFen: 1_000))
            try await store.addWish(.init(name: "心愿", targetFen: 50_000))
            try await store.savePlanning(.init(emergencyFen: 410_000, dailyFloorFen: 1_000))
            try await store.addBill(name: "房租", amountFen: 10_000, dueOn: BusinessDay.local(Date()), accountID: other)
            let initial = try await store.snapshot()
            #expect(initial.plan.projection?.discretionaryFen == 80_000 && initial.plan.gaps.first?.amountFen == 10_000)
            let goal = try #require(initial.savings.goals.first)
            let wish = try #require(initial.wishes.first)
            #expect(initial.savings.suggestionFen(for: goal, in: initial.plan) == nil)
            let count = try await withThrowingTaskGroup(of: Int.self) { group in
                group.addTask {
                    do {
                        try await store.applySavings(.reserve(accountID: wage, amountFen: 50_000), to: goal)
                        return 1
                    } catch SavingsError.insufficientRoom { return 0 }
                }
                group.addTask {
                    do {
                        try await store.adjustWish(wish, by: 50_000)
                        return 1
                    } catch WishError.insufficientRoom { return 0 }
                }
                var total = 0
                for try await result in group { total += result }
                return total
            }
            let after = try await store.snapshot()
            #expect(count == 1 && after.plan.wishesFen + after.plan.savingsFen == 50_000)
            #expect(after.plan.projection?.discretionaryFen == 30_000 && after.plan.gaps.first?.amountFen == 10_000)
            #expect(after.plan.projection?.availableToAllocateFen == 0)
        }
    }
}
