import Foundation
import GRDB
import Testing

@testable import folio

struct BalanceCheckTests {
    private func day(_ index: Int) throws -> Date {
        try #require(CreditCycle.date(String(format: "2025-01-%02d", index)))
    }

    @Test func upgradingPreservesOldBalancesAndObservations() async throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let old = try DatabaseQueue(path: url.path)
        try LedgerStore.migrator().migrate(old, upTo: "010_credit_refunds")
        try await old.write { db in
            try db.execute(
                sql: """
                    INSERT INTO accounts(id,name,kind,is_spendable,known_from) VALUES
                        ('bank','银行卡','bank',1,'2025-01-01'),('system.equity','equity','equity',0,NULL);
                    INSERT INTO operations(id,actor,action,created_at) VALUES ('bank','user','record',1735689600);
                    INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at)
                        VALUES ('bank','bank','opening','2025-01-01',1735689600);
                    INSERT INTO postings(id,transaction_id,account_id,amount_minor)
                        VALUES ('a','bank','bank',3800),('b','bank','system.equity',-3800);
                    UPDATE transactions SET status='posted' WHERE id='bank';
                    INSERT INTO balance_checks VALUES ('previous','bank',1735689600,3700,3800,'statement',NULL);
                    """)
        }
        try old.close()
        #expect(try BackupValidation.inspect(url) == 10)
        let store = try await LedgerStore.open(at: url)
        let snapshot = try await store.snapshot()
        let original = try await store.queue.read {
            try Int.fetchOne($0, sql: "SELECT observed_minor FROM balance_checks")
        }
        #expect(snapshot.cashFen == 3800 && snapshot.entries.isEmpty && original == 3700)
        #expect(snapshot.balanceChecks.isEmpty)
        try await store.close()
        #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
    }

    @Test func cashAdjustmentDoesNotChangeIncomeSpendingOrLaterEntries() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let initial = try await store.snapshot()
            let bank = try #require(initial.accounts.first?.id)
            try await store.record(.init(kind: .income, amountFen: 5_000, accountID: bank), date: day(2))
            try await store.record(.init(kind: .expense, amountFen: 5_000, accountID: bank), date: day(2))
            try await store.queue.write { db in
                try db.execute(
                    sql: "INSERT INTO holds(id,account_id,amount_minor,started_at) VALUES ('hold',?,1000,1)",
                    arguments: [bank])
            }
            let check = try await store.recordBalanceCheck(
                accountID: bank, observedFen: 496_150, expectedLedgerFen: 500_000, note: " 对照银行 ", date: day(3))
            let pending = try await store.snapshot(on: day(2))
            #expect(pending.balanceChecks.first?.differenceFen == -3_850 && pending.cashFen == 499_000)
            #expect(pending.balanceChecks.first?.note == "对照银行" && pending.balanceChecks.first?.needsReview == true)
            let request = UUID()
            let posting = try await store.adjustBalance(checkID: check, requestID: request, date: day(4))
            let retry = try await store.adjustBalance(checkID: check, requestID: request, date: day(4))
            #expect(posting == retry)
            let adjusted = try await store.snapshot(on: day(2))
            #expect(adjusted.balanceChecks.first?.remainingFen == 0 && adjusted.cashFen == 495_150)
            #expect(adjusted.plan.projection?.discretionaryFen == 495_150 && adjusted.netFundsFen == 495_150)
            #expect(adjusted.entries.map(\.id) == pending.entries.map(\.id) && adjusted.todayExpenseFen == 5_000)
            try await store.record(.init(kind: .expense, amountFen: 200, accountID: bank), date: day(5))
            let later = try await store.snapshot(on: day(5))
            #expect(later.balanceChecks.first?.remainingFen == 0 && later.todayExpenseFen == 200)
            await #expect(throws: BalanceCheckError.stale) {
                try await store.undoBalanceAdjustment(id: posting, expectedLedgerFen: 496_150)
            }
            let undo = UUID()
            try await store.undoBalanceAdjustment(id: posting, expectedLedgerFen: 495_950, requestID: undo)
            try await store.undoBalanceAdjustment(id: posting, expectedLedgerFen: 495_950, requestID: undo)
            let restored = try await store.snapshot(on: day(5))
            #expect(restored.accounts.first?.balanceFen == 499_800 && restored.cashFen == 498_800)
            #expect(restored.entries.count == 3 && restored.todayExpenseFen == 200)
            #expect(
                restored.balanceChecks.first?.reversedAt != nil && restored.balanceChecks.first?.needsReview == true)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func backfillsReconcileTheOriginalCutoffAndInvalidateAnOldCorrection() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let initial = try await store.snapshot()
            let bank = try #require(initial.accounts.first?.id)
            let check = try await store.recordBalanceCheck(
                accountID: bank, observedFen: 496_150, expectedLedgerFen: 500_000, date: day(3))
            try await store.record(.init(kind: .expense, amountFen: 3_850, accountID: bank), date: day(2))
            try await store.record(.init(kind: .income, amountFen: 9_000, accountID: bank), date: day(4))
            let resolved = try await store.snapshot(on: day(4))
            #expect(resolved.balanceChecks.first?.remainingFen == 0 && resolved.cashFen == 505_150)
            await #expect(throws: BalanceCheckError.stale) { try await store.adjustBalance(checkID: check) }
            let match = try await store.recordBalanceCheck(
                accountID: bank, observedFen: 505_150, expectedLedgerFen: 505_150, date: day(5))
            await #expect(throws: BalanceCheckError.alreadyMatched) { try await store.adjustBalance(checkID: match) }
            let increase = try await store.recordBalanceCheck(
                accountID: bank, observedFen: 507_150, expectedLedgerFen: 505_150, date: day(5))
            let posting = try await store.adjustBalance(checkID: increase, date: day(6))
            try await store.record(.init(kind: .income, amountFen: 2_000, accountID: bank), date: day(4))
            let overlap = try await store.snapshot(on: day(4))
            #expect(overlap.balanceChecks.count == 3 && overlap.balanceChecks.first?.remainingFen == -2_000)
            try await store.undoBalanceAdjustment(id: posting, expectedLedgerFen: 509_150)
            let final = try await store.snapshot(on: day(4))
            #expect(final.balanceChecks.first?.remainingFen == 0 && final.cashFen == 507_150)
            #expect(final.entries.filter { $0.kind == .income }.map(\.amountFen).sorted() == [2_000, 9_000])
        }
    }

    @Test(arguments: [AccountKind.creditCard, .payLater])
    func debtCorrectionsPreserveActualPaymentsAndStatements(_ kind: AccountKind) async throws {
        try await AgentTestLedger.withLedger { store, url in
            let initial = try await store.snapshot()
            let bank = try #require(initial.accounts.first?.id)
            let card = try await store.addCreditAccount(
                name: "信用支付", kind: kind, statementDay: 10, paymentDay: 20, payFromID: bank, date: day(1))
            try await store.record(.init(kind: .expense, amountFen: 10_000, accountID: card), date: day(2))
            let decrease = try await store.recordBalanceCheck(
                accountID: card, observedFen: 8_000, expectedLedgerFen: 10_000, date: day(12))
            let offset = try await store.adjustBalance(checkID: decrease, date: day(12))
            let bill = try await store.closeStatement(
                accountID: card, closesOn: day(10), dueOn: day(20), reportedFen: 10_000)
            let before = try await store.snapshot(on: day(2))
            let statement = try #require(before.creditAccounts.first?.statements.first)
            #expect(statement.remainingFen == 8_000 && statement.refundedFen == 0 && statement.paidFen == 0)
            #expect(before.todayExpenseFen == 10_000 && before.plan.projection?.discretionaryFen == 492_000)
            try await store.repay(statementID: bill, from: bank, amountFen: 8_000, date: day(13))
            let increase = try await store.recordBalanceCheck(
                accountID: card, observedFen: 3_000, expectedLedgerFen: 0, date: day(14))
            let principal = try await store.adjustBalance(checkID: increase, date: day(14))
            let next = try await store.closeStatement(
                accountID: card, closesOn: day(15), dueOn: day(25), reportedFen: 3_000)
            try await store.repay(statementID: next, from: bank, amountFen: 1_000, date: day(16))
            try await store.undoBalanceAdjustment(id: principal, expectedLedgerFen: 2_000, date: day(17))
            let surplus = try await store.snapshot(on: day(2))
            #expect(surplus.cardCreditFen == 1_000 && surplus.cashFen == 491_000 && surplus.creditDebtFen == 0)
            #expect(surplus.creditAccounts.first?.statements.first?.paidFen == 1_000)
            #expect(surplus.creditAccounts.first?.statements.first?.refundedFen == 0)
            try await store.undoBalanceAdjustment(id: offset, expectedLedgerFen: -1_000, date: day(18))
            let final = try await store.snapshot(on: day(2))
            #expect(final.creditDebtFen == 1_000 && final.netFundsFen == 490_000 && final.todayExpenseFen == 10_000)
            #expect(final.entries.count == 3 && final.plan.projection?.discretionaryFen == 490_000)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }
}
