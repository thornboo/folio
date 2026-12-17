import Foundation
import GRDB
import Testing

@testable import folio

struct FinancialAnalysisTests {
    private func date(_ day: String) throws -> Date {
        try #require(CreditCycle.date(day))
    }

    private func wish(_ id: String, in store: LedgerStore) async throws -> Wish {
        let data = try await store.snapshot()
        return try #require(data.wishes.first { $0.id == id })
    }

    private func writeCounters(_ store: LedgerStore) async throws -> [Int] {
        try await store.queue.read { db in
            try ["SELECT total_changes()", "PRAGMA data_version"].compactMap { try Int.fetchOne(db, sql: $0) }
        }
    }

    private func recordTickets(in store: LedgerStore, on account: String) async throws {
        // For March 1 the current window starts on January 31. The prior ticket is exactly at the default limit.
        try await store.record(
            .init(kind: .expense, amountFen: 3000, accountID: account, memo: "文具店"), date: date("2025-01-30"))
        for day in ["2025-01-31", "2025-02-12", "2025-03-01"] {
            try await store.record(
                .init(kind: .expense, amountFen: 2000, accountID: account, memo: "书店"), date: date(day))
        }
    }

    @Test func manualLedgerRanksObligationsFirstAndAnalysisNeverPostsOrApprovesAnything() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let account = try #require(try await store.snapshot().accounts.first?.id)
            try await recordTickets(in: store, on: account)
            try await store.savePlanning(.init(cadence: .monthly(15), emergencyFen: 10_000, dailyFloorFen: 2000))
            try await store.addBill(name: "房租", amountFen: 491_001, dueOn: "2025-03-14", accountID: account)
            try await store.addWish(.init(name: "耳机", targetFen: 50_000))
            let today = try date("2025-03-01")
            let snapshot = try await store.snapshot(on: today)
            #expect(snapshot.imports.batches.isEmpty && snapshot.cashFen == 491_000)
            let counters = try await writeCounters(store)
            #expect(counters.count == 2)
            let report = try await AgentCoordinator.analyze(snapshot)
            #expect(report.key.revision == snapshot.revision && report.key.day == "2025-03-01")
            #expect(report.forecast?.cashGapFen == 1)
            #expect(report.payerGaps.first?.amountFen == 1)
            #expect(report.purchase?.impact?.additionalGapFen == 50_000)
            #expect(report.signals == [.cashGap, .payerGap, .spendingRise, .wishGap, .repeatedSmall])
            let reduced = try await AgentCoordinator.analyze(snapshot, limitFen: 1999)
            #expect(reduced.signals == [.cashGap, .payerGap, .wishGap])
            #expect(reduced.previewSelection(retaining: nil) == Set(reduced.signals))
            #expect(reduced.previewSelection(retaining: [.cashGap, .repeatedSmall]) == [.cashGap])
            #expect(reduced.previewSelection(retaining: [.repeatedSmall]).isEmpty)
            #expect(report.previewSelection(retaining: []).isEmpty)
            let replay = try await AgentCoordinator.analyze(snapshot)
            #expect(replay.signals == report.signals && replay.key == report.key)
            let after = try await store.snapshot(on: today)
            #expect(after.cashFen == snapshot.cashFen && after.entries.map(\.id) == snapshot.entries.map(\.id))
            #expect(after.wishes == snapshot.wishes && after.plan.dueBills == snapshot.plan.dueBills)
            #expect(try await writeCounters(store) == counters)
        }
    }

    @Test func reserveAndLivingWarningsAreExclusiveAndDoNotDuplicateAPayerShortfall() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let today = try date("2025-03-01")
            let payer = try await store.addAccount(name: "房租卡", kind: .bank, openingFen: 0, date: today)
            try await store.addBill(name: "房租", amountFen: 476_000, dueOn: "2025-03-10", accountID: payer)
            func report(_ emergency: Int64) async throws -> FinancialAnalysis {
                try await store.savePlanning(.init(cadence: .monthly(15), emergencyFen: emergency, dailyFloorFen: 100))
                return try await AgentCoordinator.analyze(store.snapshot(on: today))
            }
            let exact = try await report(22_600)
            #expect(exact.forecast?.remainingFen == 0 && exact.signals == [.payerGap])
            let living = try await report(22_601)
            #expect(living.forecast?.budgetGapFen == 1 && living.signals == [.payerGap, .livingGap])
            let reserved = try await report(24_001)
            #expect(reserved.forecast?.discretionaryFen == -1 && reserved.forecast?.budgetGapFen == 1401)
            #expect(reserved.payerGaps.first?.id == payer && reserved.payerGaps.first?.amountFen == 476_000)
            #expect(reserved.signals == [.payerGap, .reserveGap])
        }
    }

    @Test func changingTheLimitAndMovingOneDayReclassifyBothComparisonWindows() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let account = try #require(try await store.snapshot().accounts.first?.id)
            try await recordTickets(in: store, on: account)
            let snapshot = try await store.snapshot(on: date("2025-03-01"))
            let full = try await AgentCoordinator.analyze(snapshot, limitFen: 3000)
            #expect(full.spending?.deltaFen == 3000 && full.signals == [.spendingRise, .repeatedSmall])
            let noHistory = try await AgentCoordinator.analyze(snapshot, limitFen: 2000)
            #expect(noHistory.key.limitFen == 2000 && noHistory.key != full.key)
            #expect(noHistory.spending?.previous.totalFen == 0 && noHistory.spending?.current.totalFen == 6000)
            #expect(noHistory.signals == [.repeatedSmall])
            let none = try await AgentCoordinator.analyze(snapshot, limitFen: 1999)
            #expect(none.spending?.current.entries.isEmpty == true && none.signals.isEmpty)
            let tomorrow = try await AgentCoordinator.analyze(store.snapshot(on: date("2025-03-02")))
            #expect(tomorrow.key.day == "2025-03-02" && tomorrow.spending?.current.totalFen == 4000)
            #expect(tomorrow.spending?.previous.totalFen == 5000 && tomorrow.signals.isEmpty)
        }
    }

    @Test func aPricierPairCannotHideASeparateMerchantWithThreePurchases() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let account = try #require(try await store.snapshot().accounts.first?.id)
            let today = try date("2025-03-01")
            for name in ["咖啡店", "书店", "咖啡店", "书店", "咖啡店"] {
                let amount: Int64 = name == "书店" ? 2500 : 1000
                try await store.record(
                    .init(kind: .expense, amountFen: amount, accountID: account, memo: name), date: today)
            }
            let report = try await AgentCoordinator.analyze(store.snapshot(on: today))
            #expect(report.spending?.leadingGroup?.id == "书店")
            #expect(report.spending?.frequentGroup?.id == "咖啡店")
            #expect(report.signals == [.repeatedSmall])
        }
    }

    @Test func paydayOpensTheNextWindowButOnlyPostedIncomeCoversTheShortfall() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let account = try #require(try await store.snapshot().accounts.first?.id)
            try await store.savePlanning(.init(cadence: .monthly(15)))
            try await store.addBill(name: "房租", amountFen: 500_001, dueOn: "2025-03-15")
            let before = try await AgentCoordinator.analyze(store.snapshot(on: date("2025-03-14")))
            #expect(before.forecast?.window.endExclusive == "2025-03-15" && before.signals.isEmpty)
            let payday = try date("2025-03-15")
            let unpaid = try await AgentCoordinator.analyze(store.snapshot(on: payday))
            #expect(unpaid.forecast?.window.endExclusive == "2025-04-15" && unpaid.signals == [.cashGap])
            #expect(unpaid.forecast?.firstCashGapDay == "2025-03-15" && unpaid.forecast?.cashGapFen == 1)
            try await store.record(.init(kind: .income, amountFen: 1, accountID: account), date: payday)
            let covered = try await AgentCoordinator.analyze(store.snapshot(on: payday))
            #expect(covered.key != unpaid.key && covered.forecast?.finalCashFen == 0 && covered.signals.isEmpty)
        }
    }

    @Test func onlyTheFirstActiveWishIsSimulatedAndAClosedListHasNoPurchase() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let bank = try #require(try await store.snapshot().accounts.first?.id)
            let paused = try await store.addWish(.init(name: "暂停", targetFen: 700_000, priority: .high))
            try await store.adjustWish(wish(paused, in: store), by: 10_000)
            try await store.setWish(wish(paused, in: store), status: .paused)
            let cancelled = try await store.addWish(.init(name: "取消", targetFen: 800_000, priority: .high))
            try await store.setWish(wish(cancelled, in: store), status: .cancelled)
            let bought = try await store.addWish(.init(name: "已购", targetFen: 5000, priority: .high))
            try await store.recordWishPurchase(wish(bought, in: store), from: bank, amountFen: 5000)
            let inactive = try await AgentCoordinator.analyze(store.snapshot())
            #expect(inactive.purchase == nil && inactive.signals.isEmpty)
            let early = try await store.addWish(.init(name: "耳机", targetFen: 485_000, targetDay: "2027-05-10"))
            try await store.adjustWish(wish(early, in: store), by: 20_000)
            let later = try await store.addWish(.init(name: "电脑", targetFen: 490_000, targetDay: "2027-05-11"))
            try await store.addWish(.init(name: "低优先", targetFen: 600_000, priority: .low, targetDay: "2027-01-01"))
            let first = try await AgentCoordinator.analyze(store.snapshot())
            #expect(first.purchase?.wish.id == early && first.purchase?.impact?.appliedFen == 20_000)
            #expect(first.purchase?.impact?.after.remainingFen == 0 && first.signals.isEmpty)
            try await store.setWish(wish(early, in: store), status: .cancelled)
            let next = try await AgentCoordinator.analyze(store.snapshot())
            #expect(next.purchase?.wish.id == later && next.purchase?.impact?.additionalGapFen == 5000)
            #expect(next.signals == [.wishGap])
        }
    }

    @Test func aCreditOnlyLedgerStillExplainsSpendingWithoutInventingCash() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try await LedgerStore.open(at: folder.appending(path: "ledger.sqlite"))
        let start = try date("2025-01-01")
        let card = try await store.addCreditAccount(
            name: "花呗", kind: .payLater, statementDay: 5, paymentDay: 15, date: start)
        try await recordTickets(in: store, on: card)
        let id = try await store.addWish(.init(name: "耳机", targetFen: 10_000))
        let snapshot = try await store.snapshot(on: date("2025-03-01"))
        try await store.close()
        #expect(snapshot.cashFen == nil && snapshot.accounts.isEmpty)
        let report = try await AgentCoordinator.analyze(snapshot)
        #expect(report.forecast == nil && report.payerGaps.isEmpty)
        #expect(report.purchase?.wish.id == id && report.purchase?.impact == nil)
        #expect(report.spending?.current.totalFen == 6000)
        #expect(report.signals == [.spendingRise, .repeatedSmall])
    }
}
