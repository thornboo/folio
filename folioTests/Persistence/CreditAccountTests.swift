import Foundation
import Testing

@testable import folio

struct CreditAccountTests {
    private func withLedger(_ body: (LedgerStore, URL) async throws -> Void) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "ledger.sqlite")
        let store = try await LedgerStore.open(at: file)
        try await body(store, file)
    }

    @Test func creditAndCashStaySeparateAcrossRestarts() async throws {
        try await withLedger { store, file in
            let bank = try await store.addAccount(name: "招商银行卡", kind: .bank, openingFen: 500_000)
            let key = UUID()
            for _ in 0..<2 {
                try await store.addCreditAccount(
                    name: "花呗", kind: .payLater, limitFen: 100_000,
                    statementDay: 31, paymentDay: 10, payFromID: bank, openingDebtFen: 10_000, requestID: key)
            }
            let purchase = try await store.record(
                .init(
                    kind: .expense, amountFen: 1680, accountID: key.uuidString,
                    channel: "支付宝", memo: "咖啡", category: "餐饮"))
            try await store.close()
            let next = try await LedgerStore.open(at: file)
            let snapshot = try await next.snapshot()
            let card = try #require(snapshot.creditAccounts.first)
            #expect(snapshot.accounts.count == 1 && snapshot.creditAccounts.count == 1)
            #expect(snapshot.cashFen == 500_000 && snapshot.todayExpenseFen == 1680)
            #expect(card.unbilledFen == 11_680 && card.availableFen == 88_320 && card.billedFen == 0)
            #expect(card.payFromID == bank)
            #expect(snapshot.entries.first?.channel == "支付宝")
            #expect(card.unbilled.filter(\.isOpening).count == 1)
            try await next.reverse(transactionID: purchase)
            let reversed = try await next.snapshot()
            #expect(reversed.cashFen == 500_000 && reversed.todayExpenseFen == 0)
            #expect(reversed.creditAccounts.first?.outstandingFen == 10_000)
            #expect(reversed.creditAccounts.first?.unbilled.count == 1)
            #expect(reversed.entries.first?.isReversed == true)
            try await next.close()
        }
    }

    @Test func creditCannotBeUsedAsCashOrExceedTheRecordedLimit() async throws {
        try await withLedger { store, _ in
            let card = try await store.addCreditAccount(
                name: "信用卡", kind: .creditCard, limitFen: 2000,
                statementDay: 10, paymentDay: 20)
            let bank = try await store.addAccount(name: "银行卡", kind: .bank, openingFen: 0)
            for draft in [
                EntryDraft(kind: .income, amountFen: 20, accountID: card),
                EntryDraft(kind: .transfer, amountFen: 20, accountID: card, destinationID: bank),
                EntryDraft(kind: .transfer, amountFen: 20, accountID: bank, destinationID: card),
            ] {
                await #expect(throws: LedgerError.self) { try await store.record(draft) }
            }
            await #expect(throws: CreditError.overLimit) {
                try await store.record(.init(kind: .expense, amountFen: 2001, accountID: card))
            }
            await #expect(throws: LedgerError.self) {
                try await store.addAccount(name: "信用卡", kind: .bank, openingFen: 0)
            }
            await #expect(throws: CreditError.invalidSchedule) {
                try await store.addCreditAccount(name: "新卡", kind: .creditCard, statementDay: 0, paymentDay: 10)
            }
            await #expect(throws: CreditError.invalidPayer) {
                try await store.addCreditAccount(
                    name: "新卡", kind: .creditCard, statementDay: 1, paymentDay: 10, payFromID: card)
            }
            let snapshot = try await store.snapshot()
            #expect(snapshot.creditAccounts.count == 1)
            #expect(snapshot.creditAccounts.first?.unbilled.isEmpty == true)
            #expect(snapshot.entries.isEmpty)
            try await store.close()
        }
    }

    @Test func reschedulingOpeningDebtDoesNotBreakSettingsRetries() async throws {
        try await withLedger { store, _ in
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater,
                statementDay: 10, paymentDay: 20, openingDebtFen: 3200)
            let edit = UUID()
            let terms = CreditTerms(limitFen: nil, statementDay: 10, paymentDay: 25, payFromID: nil)
            for _ in 0..<2 {
                try await store.updateAccount(accountID: card, name: "花呗", credit: terms, requestID: edit)
            }
            let result = try await store.snapshot()
            #expect(result.creditAccounts.first?.terms == terms)
            #expect(result.creditAccounts.first?.unbilledFen == 3200)
            try await store.close()
        }
    }
}
