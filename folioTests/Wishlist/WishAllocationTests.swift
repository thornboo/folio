import Foundation
import Testing

@testable import folio

struct WishAllocationTests {
    private func withStore(_ run: (LedgerStore, String) async throws -> Void) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try await LedgerStore.open(at: folder.appending(path: "ledger.sqlite"))
        let bank = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000)
        try await store.savePlanning(.init(emergencyFen: 300_000, dailyFloorFen: 5_000))
        for (name, priority, day) in [
            ("旅行", WishPriority.low, nil as String?), ("电脑", .high, "2028-09-01"),
            ("耳机", .high, "2028-05-01"), ("收藏", .high, "2028-01-01"),
        ] {
            let id = try await store.addWish(.init(name: name, targetFen: 20_000, priority: priority, targetDay: day))
            if name != "收藏" {
                let wish = try #require(try await store.snapshot().wishes.first { $0.id == id })
                try await store.setWish(wish, status: .saving)
            }
        }
        try await run(store, bank)
        try await store.close()
    }

    @Test func confirmedSavingsRespectLivingFloorPriorityDeadlineAndOptionalCap() async throws {
        try await withStore { store, _ in
            let snapshot = try await store.snapshot()
            let proposal = try #require(snapshot.wishAllocation())
            #expect(proposal.lines.map(\.name) == ["耳机", "电脑", "旅行"])
            #expect(proposal.lines.map(\.changeFen) == [20_000, 20_000, 10_000])
            #expect(proposal.totalFen == 50_000 && !proposal.releasing && proposal.remainingFen == 0)
            #expect(snapshot.wishAllocation(limitFen: 50_001) == nil)
            #expect(snapshot.wishAllocation(limitFen: 0) == nil)
            #expect(try await store.snapshot().plan.wishesFen == 0)
            let capped = try #require(snapshot.wishAllocation(limitFen: 23_456))
            #expect(capped.lines.map(\.changeFen) == [20_000, 3456])
            let key = UUID()
            for _ in 0..<2 { try await store.applyWishAllocation(capped, requestID: key) }
            await #expect(throws: LedgerError.mismatchedRetry) {
                try await store.applyWishAllocation(proposal, requestID: key)
            }
            await #expect(throws: WishError.allocationChanged) { try await store.applyWishAllocation(proposal) }
            let result = try await store.snapshot()
            #expect(result.plan.wishesFen == 23_456 && result.entries.isEmpty && result.cashFen == 500_000)
            #expect(
                result.plan.projection?.discretionaryFen == capped.afterFen
                    && result.wishAllocation()?.totalFen == 26_544)
            #expect(result.wishes.filter { $0.status == .watching }.first?.reservedFen == 0)
        }
    }

    @Test func releaseIsSuggestedOnlyForTheShortfallAndNeverConsumesDebtOrEmergencyMoney() async throws {
        try await withStore { store, bank in
            let proposal = try #require(try await store.snapshot().wishAllocation())
            try await store.applyWishAllocation(proposal)
            let saved = try await store.snapshot()
            let trip = try #require(saved.wishes.first { $0.draft.name == "旅行" })
            try await store.setWish(trip, status: .paused)
            #expect(try await store.snapshot().wishAllocation() == nil)
            try await store.record(.init(kind: .expense, amountFen: 18_000, accountID: bank))
            let state = try await store.snapshot()
            let release = try #require(state.wishAllocation())
            #expect(state.plan.wishesFen == 50_000)
            #expect(release.releasing && release.budgetFen == 18_000)
            #expect(release.lines.map(\.name) == ["旅行", "电脑"])
            #expect(release.lines.map(\.changeFen) == [-10_000, -8000])
            try await store.applyWishAllocation(release)
            let after = try await store.snapshot()
            #expect(after.plan.settings.emergencyFen == 300_000 && after.plan.projection?.livingShortfallFen == 0)
            #expect(after.wishAllocation() == nil && after.cashFen == state.cashFen)
            #expect(after.wishes.first { $0.id == trip.id }?.status == .paused)
            try await store.record(.init(kind: .expense, amountFen: 200_000, accountID: bank))
            let urgent = try #require(try await store.snapshot().wishAllocation())
            #expect(urgent.budgetFen == 200_000 && urgent.totalFen == 32_000 && urgent.remainingFen == 168_000)
            try await store.applyWishAllocation(urgent)
            let empty = try await store.snapshot()
            #expect(empty.wishAllocation() == nil && empty.plan.wishesFen == 0)
            #expect(empty.plan.settings.emergencyFen == 300_000 && empty.entries.count == 2)
        }
    }

    @Test func changedBalanceOrOrderingCancelsTheEntireBatchAndAllowsFreshReview() async throws {
        try await withStore { store, bank in
            let stale = try #require(try await store.snapshot().wishAllocation(limitFen: 10_000))
            try await store.record(.init(kind: .expense, amountFen: 1, accountID: bank))
            let key = UUID()
            await #expect(throws: WishError.allocationChanged) {
                try await store.applyWishAllocation(stale, requestID: key)
            }
            let next = try await store.snapshot()
            let earlier = try #require(next.wishAllocation())
            let trip = try #require(next.wishes.first { $0.draft.name == "旅行" })
            try await store.setWish(trip, status: .paused)
            await #expect(throws: WishError.allocationChanged) {
                try await store.applyWishAllocation(earlier, requestID: key)
            }
            let current = try await store.snapshot()
            #expect(current.wishes.allSatisfy { $0.changes.isEmpty })
            let fresh = try #require(current.wishAllocation())
            #expect(fresh.totalFen == 40_000 && fresh.remainingFen == 9_999)
            try await store.applyWishAllocation(fresh, requestID: key)
            #expect(try await store.snapshot().plan.wishesFen == 40_000)
        }
    }

    @Test func uncertainSpendingOrPayerGapsNeverTriggerPositiveSuggestions() async throws {
        try await withStore { store, _ in
            let initial = try await store.snapshot()
            #expect(WishAllocation(wishes: initial.wishes, plan: initial.plan, hasPending: true) == nil)
            try await store.savePlanning(.init(emergencyFen: 300_000))
            #expect(try await store.snapshot().wishAllocation() == nil)
            let wallet = try await store.addAccount(name: "零钱", kind: .wallet, openingFen: 1_000)
            try await store.savePlanning(.init(emergencyFen: 300_000, dailyFloorFen: 5_000))
            try await store.addBill(name: "电话", amountFen: 5_000, dueOn: initial.plan.window.today, accountID: wallet)
            let constrained = try await store.snapshot()
            #expect(constrained.plan.projection?.availableToAllocateFen == 46_000 && !constrained.plan.gaps.isEmpty)
            #expect(constrained.wishAllocation() == nil)
        }
    }
}
