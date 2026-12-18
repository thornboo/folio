import Foundation
import Testing

@testable import folio

struct FundingOfferTests {
    private func withLedger(_ run: (LedgerStore, String, String) async throws -> Void) async throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + "/ledger.sqlite")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = try await LedgerStore.open(at: file)
        let paying = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 200_000)
        let other = try await store.addAccount(name: "储蓄卡", kind: .bank, openingFen: 300_000)
        try await store.savePlanning(.init(dailyFloorFen: 5000))
        try await store.addBill(name: "房租", amountFen: 180_000, dueOn: BusinessDay.local(Date()), accountID: paying)
        try await store.addSavingsGoal(.init(name: "旅行", monthlyFen: 50_000))
        try await run(store, paying, other)
        try await store.close()
    }

    @Test func confirmingIsCappedByBothTheAccountAndTheOfferAndCanBeRetried() async throws {
        try await withLedger { store, paying, other in
            let ledger = try await store.snapshot()
            let goal = try #require(ledger.savings.goals.first)
            let basis = try await AgentCoordinator.funding(in: ledger)
            let plan = try FundingPlan(.balanced, basis: basis)
            let offer = try #require(FundingOffer(.savings(goal.id), plan: plan, basis: basis))
            #expect(offer.roomFen(in: paying) == 20_000 && offer.roomFen(in: other) == 50_000)
            #expect(offer.roomFen(in: "unlisted") == 0)
            let id = UUID()
            for (account, value) in [(paying, Int64(20_001)), (other, 50_001)] {
                await #expect(throws: PlanningError.planChanged) {
                    try await store.applySavings(
                        .reserve(accountID: account, amountFen: value), to: goal, requestID: id, funding: offer)
                }
            }
            let untouched = try await store.snapshot()
            #expect(untouched.savings.totalFen == 0 && untouched.plan.projection?.discretionaryFen == 320_000)
            for _ in 0..<2 {
                try await store.applySavings(
                    .reserve(accountID: other, amountFen: 50_000), to: goal, requestID: id, funding: offer)
            }
            let after = try await store.snapshot()
            #expect(after.cashFen == 500_000 && after.savings.totalFen == 50_000 && after.entries.isEmpty)
            #expect(after.plan.projection?.discretionaryFen == 270_000 && after.savings.goals.first?.events.count == 1)
            let next = try await AgentCoordinator.funding(in: after)
            #expect(try FundingPlan(.balanced, basis: next).savings.isEmpty)
            let saved = try #require(after.savings.goals.first)
            try await store.undoSavings(try #require(saved.events.first), in: saved)
            #expect(try await store.snapshot().plan.projection?.discretionaryFen == 320_000)
        }
    }

    @Test func changedObligationsRejectAnOtherwiseAffordableOldTrial() async throws {
        try await withLedger { store, _, other in
            let ledger = try await store.snapshot()
            let goal = try #require(ledger.savings.goals.first)
            let basis = try await AgentCoordinator.funding(in: ledger)
            let plan = try FundingPlan(.save(70_000), basis: basis)
            let offer = try #require(FundingOffer(.unassigned(goal.id), plan: plan, basis: basis))
            #expect(offer.maximumFen == 20_000)
            #expect(FundingOffer(.unassigned("missing"), plan: plan, basis: basis) == nil)
            let blocked = try FundingPlan(.save(180_000), basis: basis)
            #expect(FundingOffer(.savings(goal.id), plan: blocked, basis: basis) == nil)
            try await store.addBill(name: "网费", amountFen: 100, dueOn: BusinessDay.local(Date()), accountID: other)
            await #expect(throws: PlanningError.planChanged) {
                try await store.applySavings(.reserve(accountID: other, amountFen: 2000), to: goal, funding: offer)
            }
            #expect(try await store.snapshot().savings.totalFen == 0)
            let fresh = try await AgentCoordinator.funding(in: store.snapshot())
            let replacement = try FundingPlan(.save(70_000), basis: fresh)
            let confirmed = try #require(FundingOffer(.unassigned(goal.id), plan: replacement, basis: fresh))
            try await store.applySavings(.reserve(accountID: other, amountFen: 2000), to: goal, funding: confirmed)
            #expect(try await store.snapshot().savings.totalFen == 2000)
        }
    }

    @Test func wishPreviewAndSavingsCannotBothClaimAnOldAmount() async throws {
        try await withLedger { store, _, other in
            let id = try await store.addWish(.init(name: "相机", targetFen: 160_000))
            let watching = try #require(try await store.snapshot().wishes.first)
            try await store.setWish(watching, status: .saving)
            let ledger = try await store.snapshot()
            let goal = try #require(ledger.savings.goals.first)
            let wish = try #require(ledger.wishes.first)
            let basis = try await AgentCoordinator.funding(in: ledger)
            let plan = try FundingPlan(.balanced, basis: basis)
            let wishOffer = try #require(FundingOffer(.wish(id), plan: plan, basis: basis))
            let saving = try #require(FundingOffer(.savings(goal.id), plan: plan, basis: basis))
            #expect(wishOffer.maximumFen == 120_000 && saving.maximumFen == 50_000)
            for invalid in [Int64(120_001), -100] {
                await #expect(throws: PlanningError.planChanged) {
                    try await store.adjustWish(wish, by: invalid, funding: wishOffer)
                }
            }
            await #expect(throws: PlanningError.planChanged) {
                try await store.adjustWish(wish, by: 100, funding: saving)
            }
            let request = UUID()
            for _ in 0..<2 {
                try await store.adjustWish(wish, by: 120_000, requestID: request, funding: wishOffer)
            }
            await #expect(throws: PlanningError.planChanged) {
                try await store.applySavings(.reserve(accountID: other, amountFen: 50_000), to: goal, funding: saving)
            }
            let after = try await store.snapshot()
            #expect(after.cashFen == 500_000 && after.plan.wishesFen == 120_000 && after.entries.isEmpty)
            #expect(after.savings.totalFen == 0 && after.plan.projection?.discretionaryFen == 200_000)
        }
    }
}
