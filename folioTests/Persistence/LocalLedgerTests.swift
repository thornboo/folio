import Foundation
import SQLite3
import Testing

@testable import folio

struct LocalLedgerTests {
    private func withLedger(_ body: (LedgerStore, URL) async throws -> Void) async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.sqlite")
        let store = try await LedgerStore.open(at: url)
        try await body(store, url)
    }

    @Test func expenseAndReversalSurviveSeparateLaunches() async throws {
        try await withLedger { store, url in
            let empty = try await store.snapshot()
            #expect(empty.accounts.isEmpty)
            #expect(empty.cashFen == nil)
            let bank = try await store.addAccount(name: "招商银行卡", kind: .bank, openingFen: 1_000_000)
            let memo = "咖啡 '小杯' • \"热饮\""
            let draft = EntryDraft(
                kind: .expense, amountFen: 1_680, accountID: bank, channel: "支付宝", memo: memo, category: "餐饮"
            )
            let request = UUID()
            let id = try await store.record(draft, requestID: request)
            try await store.close()

            let reopened = try await LedgerStore.open(at: url)
            let saved = try await reopened.snapshot()
            #expect(saved.accounts.map(\.balanceFen) == [998_320])
            #expect(saved.cashFen == 998_320)
            #expect(saved.todayExpenseFen == 1_680)
            #expect(saved.entries.map(\.id) == [id])
            let entry = try #require(saved.entries.first)
            #expect(entry.amountFen == 1_680)
            #expect(entry.memo == memo)
            #expect(entry.channel == "支付宝")
            #expect(entry.category == "餐饮")
            #expect(!entry.isReversed)
            let retry = try await reopened.record(draft, requestID: request)
            #expect(retry == id)
            let undoRequest = UUID()
            let undoID = try await reopened.reverse(transactionID: id, requestID: undoRequest)
            try await reopened.close()

            let restored = try await LedgerStore.open(at: url)
            let retryUndo = try await restored.reverse(transactionID: id, requestID: undoRequest)
            #expect(retryUndo == undoID)
            await #expect(throws: (any Error).self) {
                _ = try await restored.reverse(transactionID: id)
            }
            let final = try await restored.snapshot()
            #expect(final.accounts.map(\.balanceFen) == [1_000_000])
            #expect(final.cashFen == 1_000_000)
            #expect(final.todayExpenseFen == 0)
            #expect(final.entries.map(\.id) == [id])
            #expect(final.entries.first?.isReversed == true)
            try await restored.close()
        }
    }

    @Test func transfersMoveFundsWithoutChangingTotalCashOrSpending() async throws {
        try await withLedger { store, _ in
            let bank = try await store.addAccount(name: "银行卡", kind: .bank, openingFen: 0)
            let wallet = try await store.addAccount(name: "微信余额", kind: .wallet, openingFen: 500)
            let income = try await store.record(.init(kind: .income, amountFen: 10_000, accountID: bank))
            let transfer = try await store.record(
                .init(kind: .transfer, amountFen: 3_000, accountID: bank, destinationID: wallet)
            )
            let moved = try await store.snapshot()
            #expect(moved.accounts.first { $0.id == bank }?.balanceFen == 7_000)
            #expect(moved.accounts.first { $0.id == wallet }?.balanceFen == 3_500)
            #expect(moved.cashFen == 10_500)
            #expect(moved.todayExpenseFen == 0)
            #expect(moved.entries.count == 2)
            _ = try await store.reverse(transactionID: transfer)
            let returned = try await store.snapshot()
            #expect(returned.accounts.first { $0.id == bank }?.balanceFen == 10_000)
            #expect(returned.accounts.first { $0.id == wallet }?.balanceFen == 500)
            _ = try await store.reverse(transactionID: income)
            let initial = try await store.snapshot()
            #expect(initial.cashFen == 500)
            #expect(initial.entries.map(\.isReversed) == [true, true])
            try await store.close()
        }
    }

    @Test func invalidAmountsAndAccountsHaveNoSideEffects() async throws {
        try await withLedger { store, _ in
            let bank = try await store.addAccount(name: "银行卡", kind: .bank, openingFen: 100)
            let drafts: [EntryDraft] = [
                .init(kind: .expense, amountFen: 0, accountID: bank),
                .init(kind: .income, amountFen: -1, accountID: bank),
                .init(kind: .expense, amountFen: .min, accountID: bank),
                .init(kind: .expense, amountFen: 1, accountID: "missing"),
                .init(kind: .transfer, amountFen: 1, accountID: bank, destinationID: bank),
                .init(kind: .transfer, amountFen: 1, accountID: bank, destinationID: "missing"),
            ]
            for draft in drafts {
                await #expect(throws: (any Error).self) {
                    _ = try await store.record(draft)
                }
            }
            let unchanged = try await store.snapshot()
            #expect(unchanged.cashFen == 100)
            #expect(unchanged.entries.isEmpty)
            try await store.close()
        }
    }

    @Test func concurrentIdenticalAmountsDeduplicateOnlyMatchingRequests() async throws {
        try await withLedger { store, _ in
            let accountRequest = UUID()
            let bank = try await store.addAccount(name: "银行卡", kind: .bank, openingFen: 100, requestID: accountRequest)
            let retry = try await store.addAccount(name: "银行卡", kind: .bank, openingFen: 100, requestID: accountRequest)
            #expect(retry == bank)
            let shared = UUID()
            let ids = try await withThrowingTaskGroup(of: String.self) { group in
                for index in 0..<16 {
                    let request = index < 8 ? shared : UUID()
                    group.addTask {
                        try await store.record(.init(kind: .expense, amountFen: 1, accountID: bank), requestID: request)
                    }
                }
                var results: [String] = []
                for try await id in group { results.append(id) }
                return results
            }
            let saved = try await store.snapshot()
            #expect(Set(ids).count == 9)
            #expect(saved.entries.count == 9)
            #expect(saved.cashFen == 91)
            #expect(saved.todayExpenseFen == 9)
            try await store.close()
        }
    }

    @Test func failedPostingRollsBackDraftAndRequestBeforeRetry() async throws {
        try await withLedger { store, url in
            let cash = try await store.addAccount(name: "现金", kind: .cash, openingFen: 500)
            let draft = EntryDraft(kind: .expense, amountFen: 100, accountID: cash)
            let request = UUID()
            try execute(
                """
                CREATE TRIGGER simulate_failure BEFORE UPDATE OF status ON transactions
                WHEN NEW.status='posted' AND NEW.kind='expense'
                BEGIN SELECT RAISE(ABORT, 'test interruption'); END;
                """, at: url)
            await #expect(throws: (any Error).self) {
                _ = try await store.record(draft, requestID: request)
            }
            let failed = try await store.snapshot()
            #expect(failed.cashFen == 500)
            #expect(failed.entries.isEmpty)
            try execute("DROP TRIGGER simulate_failure", at: url)
            _ = try await store.record(draft, requestID: request)
            let retried = try await store.snapshot()
            #expect(retried.cashFen == 400)
            #expect(retried.entries.count == 1)
            try await store.close()
        }
    }

    @Test func retriesCannotChangeTheOriginalPayloadOrAccount() async throws {
        try await withLedger { store, _ in
            let key = UUID()
            let bank = try await store.addAccount(name: "Bank", kind: .bank, openingFen: 10_000, requestID: key)
            await #expect(throws: LedgerError.self) {
                try await store.addAccount(name: "Bank", kind: .bank, openingFen: 11_000, requestID: key)
            }
            let request = UUID()
            try await store.record(.init(kind: .expense, amountFen: 1, accountID: bank), requestID: request)
            let earlier = Date().addingTimeInterval(-3 * 86_400)
            await #expect(throws: LedgerError.self) {
                try await store.addAccount(name: "Bank", kind: .bank, openingFen: 10_000, requestID: key, date: earlier)
            }
            await #expect(throws: LedgerError.self) {
                try await store.record(
                    .init(kind: .expense, amountFen: 1, accountID: bank), requestID: request, date: earlier)
            }
            await #expect(throws: LedgerError.self) {
                try await store.record(.init(kind: .expense, amountFen: 10, accountID: bank), requestID: request)
            }
            let saved = try await store.snapshot()
            #expect(saved.cashFen == 9_999)
            #expect(saved.entries.count == 1)
            try await store.close()
        }
    }

    @Test func accountValidationAndBackdatedEntriesRespectTheOpeningDay() async throws {
        try await withLedger { store, _ in
            let date = Date().addingTimeInterval(-3 * 86_400)
            let bank = try await store.addAccount(name: " Bank ", kind: .bank, openingFen: 0, date: date)
            for (name, kind, amount) in [
                (" ", AccountKind.bank, 0), ("Bank", .wallet, 0),
                ("Loan", .consumerLoan, 0), ("Cash", .cash, -1),
            ] {
                await #expect(throws: LedgerError.self) {
                    try await store.addAccount(name: name, kind: kind, openingFen: Int64(amount))
                }
            }
            let draft = EntryDraft(kind: .expense, amountFen: 1, accountID: bank)
            await #expect(throws: LedgerError.self) {
                try await store.record(draft, date: date.addingTimeInterval(-2 * 86_400))
            }
            let entryID = try await store.record(draft, date: date)
            let saved = try await store.snapshot()
            #expect(saved.accounts.count == 1)
            #expect(saved.todayExpenseFen == 0)
            #expect(saved.cashFen == -1)
            let past = try await store.snapshot(on: date)
            #expect(past.todayExpenseFen == 1)
            let correction = try await store.reverse(transactionID: entryID)
            let final = try await store.snapshot(on: date)
            #expect(final.todayExpenseFen == 0)
            #expect(final.cashFen == 0)
            #expect(final.entries.first?.reversedAt != nil)
            #expect(correction != entryID)
            try await store.close()
        }
    }

    @Test func aggregateOverflowRollsBackBeforeTheLedgerBecomesUnreadable() async throws {
        try await withLedger { store, _ in
            let cash = try await store.addAccount(name: "A", kind: .cash, openingFen: .max)
            await #expect(throws: (any Error).self) {
                try await store.record(.init(kind: .income, amountFen: 1, accountID: cash))
            }
            try await store.record(.init(kind: .expense, amountFen: .max, accountID: cash))
            await #expect(throws: (any Error).self) {
                try await store.record(.init(kind: .expense, amountFen: 1, accountID: cash))
            }
            let state = try await store.snapshot()
            #expect(state.entries.count == 1)
            #expect(state.cashFen == 0)
            #expect(state.todayExpenseFen == Int64.max)
            try await store.close()
        }
    }

    @Test func editEntrySupportsInPlaceReclassifyAndAtomicFullUpdate() async throws {
        try await withLedger { store, _ in
            let bank = try await store.addAccount(name: "招商银行卡", kind: .bank, openingFen: 100_000)
            let originalDate = Date().addingTimeInterval(-60)
            let initial = EntryDraft(
                kind: .expense, amountFen: 2_500, accountID: bank, channel: "支付宝", memo: "咖啡", category: "餐饮"
            )
            let id = try await store.record(initial, date: originalDate)

            // 1. Category-only edit updates in place without creating a reversal.
            var recat = initial
            recat.category = "购物"
            let sameID = try await store.updateEntry(id: id, to: recat, date: originalDate)
            #expect(sameID == id)
            let afterCategory = try await store.snapshot()
            #expect(afterCategory.entries.count == 1)
            #expect(afterCategory.entries.first?.category == "购物")
            #expect(afterCategory.entries.first?.isReversed == false)
            #expect(afterCategory.cashFen == 97_500)

            // 2. Full edit (amount + memo) atomically reverses old entry and posts updated entry.
            var full = recat
            full.amountFen = 3_200
            full.memo = "精品咖啡"
            let updatedID = try await store.updateEntry(id: id, to: full, date: originalDate)
            #expect(updatedID != id)
            let afterFull = try await store.snapshot()
            let active = afterFull.entries.filter { !$0.isReversed }
            #expect(active.count == 1)
            #expect(active.first?.id == updatedID)
            #expect(active.first?.amountFen == 3_200)
            #expect(active.first?.memo == "精品咖啡")
            #expect(active.first?.category == "购物")
            #expect(afterFull.cashFen == 96_800)
            #expect(afterFull.todayExpenseFen == 3_200)
            try await store.close()
        }
    }

    @Test func amountKeypadEngineComputesExactFen() {
        var engine = AmountKeypadEngine()
        for ch in "12.50" {
            if ch == "." { engine.tapDecimal() } else { engine.tapDigit(String(ch)) }
        }
        #expect(engine.evaluatedFen == 1_250)
        engine.tapOperator("+")
        for ch in "4.3" {
            if ch == "." { engine.tapDecimal() } else { engine.tapDigit(String(ch)) }
        }
        #expect(engine.hasOperator == true)
        #expect(engine.evaluatedFen == 1_680)
        engine.evaluateInPlace()
        #expect(engine.hasOperator == false)
        #expect(engine.expression == "16.8")
        engine.tapOperator("-")
        engine.tapDigit("6")
        engine.tapDecimal()
        engine.tapDigit("8")
        #expect(engine.evaluatedFen == 1_000)
        engine.clear()
        #expect(engine.evaluatedFen == nil)
    }

    private func execute(_ sql: String, at url: URL) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let open = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil)
        try #require(open == SQLITE_OK)
        let code = sqlite3_exec(db, sql, nil, nil, nil)
        try #require(code == SQLITE_OK, "\(String(cString: sqlite3_errmsg(db)))")
    }
}
