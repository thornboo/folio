import Foundation
import Testing

@testable import folio

struct PlanningFlowTests {
    private func withLedger(_ body: (LedgerStore, URL) async throws -> Void) async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.sqlite")
        let store = try await LedgerStore.open(at: url)
        try await body(store, url)
    }

    private func day(_ number: Int, month: Int = 1, year: Int = 2025) throws -> Date {
        let calendar = Calendar(identifier: .gregorian)
        return try #require(calendar.date(from: DateComponents(year: year, month: month, day: number, hour: 12)))
    }

    @Test func emergencyEditsAreDeltasAndStaleRetriesCannotReplaceNewerSettings() async throws {
        try await withLedger { store, url in
            let empty = try await store.snapshot()
            #expect(empty.plan.projection == nil && empty.plan.window.days == 30)
            let bank = try await store.addAccount(name: "银行卡", kind: .bank, openingFen: 200_000)
            let key = UUID()
            let old = PlanningSettings(cadence: .monthly(31), emergencyFen: 30_000)
            try await store.savePlanning(old, requestID: key)
            let newer = PlanningSettings(emergencyFen: 15_000, dailyFloorFen: 5_000, reserveFutureCredit: false)
            try await store.savePlanning(newer)
            try await store.close()
            let next = try await LedgerStore.open(at: url)
            try await next.savePlanning(old, requestID: key)
            await #expect(throws: LedgerError.mismatchedRetry) { try await next.savePlanning(newer, requestID: key) }
            let saved = try await next.snapshot()
            #expect(saved.plan.settings == newer)
            #expect(saved.cashFen == 200_000 && saved.entries.isEmpty)
            #expect(saved.plan.projection?.discretionaryFen == 185_000)
            #expect(saved.plan.projection?.availableToAllocateFen == 35_000)
            let expense = try await next.record(
                .init(kind: .expense, amountFen: 2_000, accountID: bank, category: "餐饮"))
            let after = try await next.snapshot()
            #expect(after.plan.livingCostFen == 148_000)
            #expect(after.plan.projection?.availableToAllocateFen == 35_000)
            try await next.reverse(transactionID: expense)
            try await next.savePlanning(.init())
            let released = try await next.snapshot()
            #expect(released.plan.projection?.discretionaryFen == 200_000)
            #expect(released.plan.projection?.availableToAllocateFen == nil)
            try await next.close()
        }
    }

    @Test func rejectsInvalidSettingsAtomically() async throws {
        try await withLedger { store, _ in
            for invalid in [
                PlanningSettings(cadence: .monthly(0)), .init(cadence: .once("2025-02-30")),
                .init(cadence: .once("2020-01-01")), .init(emergencyFen: -1),
                .init(dailyFloorFen: 200, monthlyFloorFen: 1000), .init(dailyFloorFen: .max),
            ] {
                let key = UUID()
                await #expect(throws: (any Error).self) { try await store.savePlanning(invalid, requestID: key) }
                try await store.savePlanning(.init(), requestID: key)
            }
            let start = try await store.snapshot()
            #expect(start.plan.settings == PlanningSettings())
            try await store.close()
        }
    }

    @Test func aggregatesEstimatesByCardAndDateAndWarnsAboutOnlyTheSelectedPayer() async throws {
        try await withLedger { store, _ in
            let start = try day(1)
            let payer = try await store.addAccount(name: "还款卡", kind: .bank, openingFen: 5_000, date: start)
            let other = try await store.addAccount(name: "余额", kind: .wallet, openingFen: 45_000, date: start)
            let card = try await store.addCreditAccount(
                name: "信用卡", kind: .creditCard, statementDay: 8, paymentDay: 17,
                payFromID: payer, date: start)
            for amount: Int64 in [8_000, 6_000] {
                try await store.record(.init(kind: .expense, amountFen: amount, accountID: card), date: start)
            }
            let estimate = try await store.snapshot(on: start)
            #expect(estimate.plan.hasEstimates)
            #expect(estimate.plan.payments.count == 1 && estimate.plan.payments.first?.amountFen == 14_000)
            #expect(estimate.plan.gaps.first?.amountFen == 9_000)
            #expect(estimate.plan.projection?.discretionaryFen == 36_000)
            let statement = try await store.closeStatement(accountID: card, closesOn: day(8), dueOn: day(18))
            try await store.repay(statementID: statement, from: other, amountFen: 6_000, date: day(12))
            let paid = try await store.snapshot(on: day(12))
            #expect(!paid.plan.hasEstimates)
            #expect(paid.plan.gaps.first?.amountFen == 3_000)
            #expect(paid.plan.payments.first?.statementID == statement)
            #expect(paid.plan.payments.first?.dueOn == "2025-01-18")
            #expect(paid.plan.projection?.dueFen == 8_000 && paid.plan.projection?.discretionaryFen == 36_000)
            try await store.close()
        }
    }
}
