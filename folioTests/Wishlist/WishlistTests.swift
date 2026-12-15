import Foundation
import Testing

@testable import folio

struct WishlistTests {
    private func withStore(_ run: (LedgerStore, URL) async throws -> Void) async throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + "/ledger.sqlite")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = try await LedgerStore.open(at: file)
        try await run(store, file)
        try? await store.close()
    }

    @Test func savingAndReleasingChangeOnlyDiscretionaryCash() async throws {
        try await withStore { store, file in
            try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000)
            try await store.savePlanning(.init(emergencyFen: 300_000, dailyFloorFen: 5_000))
            let request = UUID()
            let input = WishDraft(name: "  耳机  ", targetFen: 120_000, note: "  通勤  ")
            let id = try await store.addWish(input, requestID: request)
            #expect(try await store.addWish(input, requestID: request) == id)
            var state = try await store.snapshot()
            let wish = try #require(state.wishes.first)
            #expect(wish.status == .watching && wish.draft.name == "耳机" && wish.draft.note == "通勤")
            #expect(state.plan.wishesFen == 0 && state.plan.projection?.discretionaryFen == 200_000)
            #expect(wish.maximumAddition(in: state.plan) == 50_000)
            await #expect(throws: WishError.insufficientRoom) { try await store.adjustWish(wish, by: 50_001) }
            let saveID = UUID()
            try await store.adjustWish(wish, by: 50_000, requestID: saveID)
            try await store.adjustWish(wish, by: 50_000, requestID: saveID)
            await #expect(throws: LedgerError.mismatchedRetry) {
                try await store.adjustWish(wish, by: 20_000, requestID: saveID)
            }
            await #expect(throws: WishError.stale) { try await store.adjustWish(wish, by: 1) }
            state = try await store.snapshot()
            let saving = try #require(state.wishes.first)
            #expect(saving.status == .saving && saving.reservedFen == 50_000 && saving.remainingFen == 70_000)
            #expect(state.cashFen == 500_000 && state.entries.isEmpty && state.todayExpenseFen == 0)
            #expect(state.plan.projection?.projectedCashFen == 500_000)
            #expect(
                state.plan.projection?.discretionaryFen == 150_000 && state.plan.projection?.availableToAllocateFen == 0
            )
            try await store.setWish(saving, status: .paused)
            let paused = try #require(try await store.snapshot().wishes.first)
            #expect(paused.status == .paused && paused.reservedFen == 50_000)
            await #expect(throws: WishError.paused) { try await store.adjustWish(paused, by: 1) }
            await #expect(throws: WishError.overReserved) { try await store.adjustWish(paused, by: -50_001) }
            try await store.adjustWish(paused, by: -20_000)
            let left = try #require(try await store.snapshot().wishes.first)
            #expect(left.reservedFen == 30_000 && left.status == .paused)
            try await store.setWish(left, status: .cancelled)
            try await store.close()
            let opened = try await LedgerStore.open(at: file)
            let after = try await opened.snapshot()
            let cancelled = try #require(after.wishes.first)
            #expect(cancelled.changes.map(\.amountFen) == [-30_000, -20_000, 50_000])
            #expect(cancelled.status == .cancelled && after.plan.wishesFen == 0)
            #expect(after.plan.projection?.discretionaryFen == 200_000 && after.entries.isEmpty)
            try await opened.setWish(cancelled, status: .watching)
            let watched = try #require(try await opened.snapshot().wishes.first)
            #expect(watched.status == .watching && watched.reservedFen == 0)
            try await opened.close()
        }
    }

    @Test func invalidMetadataAndUnfundedSavingsNeverLeakIntoTheLedger() async throws {
        try await withStore { store, _ in
            for invalid in [
                WishDraft(name: " ", targetFen: 1), WishDraft(name: "A", targetFen: 0),
                WishDraft(name: "A", targetFen: 1, targetDay: "2027-02-29"),
                WishDraft(name: "A", targetFen: 1, productURL: "file:///tmp/item"),
                WishDraft(name: "A", targetFen: 1, productURL: "https://user:pw@example.org"),
                WishDraft(name: "A", targetFen: 1, note: String(repeating: "旅", count: 501)),
            ] {
                await #expect(throws: WishError.self) { try await store.addWish(invalid) }
            }
            #expect(try await store.snapshot().wishes.isEmpty)
            let initial = WishDraft(name: "旅行", targetFen: 10_000)
            try await store.addWish(initial)
            let wish = try #require(try await store.snapshot().wishes.first)
            await #expect(throws: WishError.noProjection) { try await store.adjustWish(wish, by: 1) }
            for invalid: Int64 in [0, .min] {
                await #expect(throws: WishError.invalidAmount) { try await store.adjustWish(wish, by: invalid) }
            }
            try await store.addAccount(name: "现金", kind: .cash, openingFen: 30_000)
            await #expect(throws: WishError.overTarget) { try await store.adjustWish(wish, by: 10_001) }
            try await store.adjustWish(wish, by: 10_000)
            let funded = try #require(try await store.snapshot().wishes.first)
            #expect(funded.funded)
            await #expect(throws: WishError.overTarget) {
                try await store.editWish(funded, to: .init(name: "改价", targetFen: 1))
            }
            let end = Date().addingTimeInterval(86400)
            let edit = WishDraft(
                name: "春节旅行", targetFen: 20_000, priority: .high, targetDay: "2028-02-29",
                productURL: "https://example.org/path", note: "车票", coolingUntil: end)
            let request = UUID()
            try await store.editWish(funded, to: edit, requestID: request)
            let updated = try #require(try await store.snapshot().wishes.first)
            #expect(updated.draft == (try edit.validated()))
            #expect(updated.cooling(at: Date()) && !updated.cooling(at: end))
            #expect(updated.reservedFen == 10_000 && !updated.funded)
            try await store.editWish(updated, to: initial)
            try await store.editWish(funded, to: edit, requestID: request)
            let reverted = try #require(try await store.snapshot().wishes.first)
            #expect(reverted.draft == initial && !reverted.cooling(at: Date()))
            await #expect(throws: WishError.stale) { try await store.setWish(funded, status: .cancelled) }
        }
    }

    @Test func concurrentWishesShareOneAmountAndCanReleaseDuringAShortfall() async throws {
        try await withStore { store, _ in
            let bank = try await store.addAccount(name: "卡", kind: .bank, openingFen: 150_000)
            try await store.savePlanning(.init(dailyFloorFen: 3000))
            try await store.addWish(.init(name: "一", targetFen: 60_000, priority: .high))
            try await store.addWish(.init(name: "二", targetFen: 60_000, priority: .low))
            let state = try await store.snapshot()
            #expect(state.wishes.map(\.draft.name) == ["一", "二"])
            let success = try await withThrowingTaskGroup(of: Int.self) { group in
                for wish in state.wishes {
                    group.addTask {
                        do {
                            try await store.adjustWish(wish, by: 60_000)
                            return 1
                        } catch WishError.insufficientRoom { return 0 }
                    }
                }
                var count = 0
                for try await value in group { count += value }
                return count
            }
            #expect(success == 1)
            try await store.record(.init(kind: .expense, amountFen: 15_000, accountID: bank))
            let after = try await store.snapshot()
            #expect(after.plan.wishesFen == 60_000 && after.plan.projection?.livingShortfallFen == 15_000)
            let funded = try #require(after.wishes.filter(\.funded).first)
            try await store.adjustWish(funded, by: -15_000)
            let released = try await store.snapshot()
            #expect(released.plan.projection?.livingShortfallFen == 0)
            #expect(released.plan.wishesFen == 45_000 && released.cashFen == 135_000)
            #expect(released.entries.count == 1)
        }
    }
}
