import Foundation
import GRDB
import Testing

@testable import folio

struct FundTests {
    private func day(_ index: Int) throws -> Date {
        try #require(CreditCycle.date(String(format: "2025-01-%02d", index)))
    }

    private func statement(_ rows: [String], source: StatementSource = .wechat) throws -> StatementDocument {
        let csv = (["交易时间,商户,收支,金额,支付方式,交易状态,流水号"] + rows).joined(separator: "\n")
        return try StatementReader.decode(Data(csv.utf8), format: "csv", preferredSource: source)
    }

    @Test func oldHoldsStayVisibleAndCanBeReleased() async throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let old = try DatabaseQueue(path: file.path)
        try LedgerStore.migrator().migrate(old, upTo: "011_balance_checks")
        try await old.write { db in
            try db.execute(
                sql: """
                    INSERT INTO accounts(id,name,kind,is_spendable,known_from)
                        VALUES ('bank','工资卡','bank',1,'2025-01-01');
                    INSERT INTO holds(id,account_id,amount_minor,started_at,ended_at)
                        VALUES ('still','bank',2000,1735860000,NULL), ('ended','bank',100,1735860000,1735861000);
                    """)
        }
        try old.close()
        let store = try await LedgerStore.open(at: file)
        let loaded = try await store.snapshot()
        #expect(loaded.fundItems.map(\.id) == ["still"] && loaded.accounts.first?.heldFen == 2_000)
        try await store.updateFund(id: "still", action: .released)
        let released = try await store.snapshot()
        #expect(released.accounts.first?.heldFen == 0 && released.entries.isEmpty)
        try await store.close()
        #expect(try BackupValidation.inspect(file) == LedgerStore.migrations.count)
    }

    @Test func delayedCaptureAndDuplicateRefundCreditAreReviewed() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let initial = try await store.snapshot()
            let bank = try #require(initial.accounts.first?.id)
            let authorization = try await store.trackFunds(
                kind: .preauthorization, accountID: bank, merchant: "旅店押金", amountFen: 10_000,
                provider: .bank, order: "AUTH01", date: day(2))
            let wallet = "2025-01-02 12:00:00,云朵酒店,支出,80,工资卡,成功,WALLET01"
            try await AgentTestLedger.load([wallet], into: store, source: .alipay)
            let delayed = try statement(
                ["2025-01-04 12:00:00,支付宝-云朵酒店,支出,80,工资卡,成功,AUTH01"], source: .bank)
            let review = try await store.previewImport(delayed)
            #expect(review.newCount == 0 && review.reviewCount == 1)
            try await store.commitImport(review)
            let pending = try await store.snapshot()
            let entry = try #require(pending.entries.first)
            let event = try #require(pending.imports.pending.first)
            try await store.resolveImport(event, as: .match(entry.id, fundID: authorization))
            let linked = try await store.snapshot()
            #expect(linked.entries.count == 1 && linked.cashFen == 492_000 && linked.accounts.first?.heldFen == 0)
            try await store.trackFunds(
                kind: .refund, accountID: bank, merchant: "云朵酒店", amountFen: 1_000, expenseID: entry.id,
                provider: .bank, order: "BACK01", date: day(5))
            let rows = [
                "2025-01-06 10:00:00,云朵酒店,收入,10,工资卡,退款成功,BACK01",
                "2025-01-06 10:00:00,云朵酒店,收入,10,工资卡,已入账,BACK01",
            ]
            let result = try await store.previewImport(statement(rows, source: .bank))
            #expect(result.newCount == 1 && result.reviewCount == 1 && result.incomeFen == 0)
            try await store.commitImport(result)
            let returned = try await store.snapshot(on: day(2))
            #expect(returned.cashFen == 493_000 && returned.todayExpenseFen == 7_000)
        }
    }

    @Test func pendingRentReplacesItsPlanUntilManualReviewOrCancellation() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let initial = try await store.snapshot()
            let bank = try #require(initial.accounts.first?.id)
            try await store.addBill(name: "房租", amountFen: 100_000, dueOn: "2025-01-06", accountID: bank)
            let planned = try await store.snapshot(on: day(2))
            let bill = try #require(planned.plan.bills.first)
            let fund = try await store.trackFunds(
                kind: .expense, accountID: bank, merchant: "房租", amountFen: 100_000, bill: bill, date: day(3))
            let held = try await store.snapshot(on: day(3))
            #expect(planned.plan.projection?.discretionaryFen == 400_000)
            #expect(held.plan.projection?.discretionaryFen == 400_000 && held.plan.bills.isEmpty)
            await #expect(throws: PlanningError.staleBill) { try await store.payBill(bill, from: bank) }
            let doc = try statement(["2025-01-04 09:30:00,房租,支出,1000,工资卡,交易成功,RENT01"])
            let preview = try await store.previewImport(doc)
            #expect(preview.reviewCount == 1 && preview.newCount == 0)
            try await store.commitImport(preview)
            let reviewed = try await store.snapshot()
            let event = try #require(reviewed.imports.pending.first)
            try await store.resolveImport(event, as: .record(.expense, account: bank, category: nil, fundID: fund))
            let paid = try await store.snapshot(on: day(4))
            let charge = try #require(paid.entries.first)
            #expect(charge.linkedBill?.id == bill.id && paid.todayExpenseFen == 100_000 && paid.cashFen == 400_000)
            #expect(paid.plan.projection?.discretionaryFen == 400_000 && paid.plan.bills.isEmpty)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
            try await store.reverse(transactionID: charge.id)
            let reopened = try await store.snapshot(on: day(5))
            #expect(reopened.accounts.first?.heldFen == 100_000 && reopened.plan.bills.isEmpty)
            try await store.updateFund(id: fund, action: .released)
            let cancelled = try await store.snapshot(on: day(5))
            #expect(cancelled.cashFen == 500_000 && cancelled.plan.bills == [bill])
            #expect(cancelled.plan.projection?.discretionaryFen == 400_000 && cancelled.todayExpenseFen == 0)
        }
    }

    @Test func exactOrderSettlesAndUndoRestoresTheHold() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let initial = try await store.snapshot()
            let bank = try #require(initial.accounts.first?.id)
            let fund = try await store.trackFunds(
                kind: .expense, accountID: bank, merchant: "云朵面馆", amountFen: 2_850,
                provider: .wechat, order: "WX001", date: day(2))
            let document = try statement([AgentTestLedger.lunch])
            let deferred = try await store.previewImport(document, options: .init(reviewAll: true))
            #expect(deferred.settlementCount == 0 && deferred.reviewCount == 1)
            let mismatch = try statement([AgentTestLedger.lunch.replacingOccurrences(of: "28.50", with: "29.50")])
            let conflict = try await store.previewImport(mismatch)
            #expect(conflict.newCount == 0 && conflict.reviewCount == 1)
            let preview = try await store.previewImport(document)
            #expect(preview.items.first?.settlement?.itemID == fund && preview.expenseFen == 2_850)
            let batch = try await store.commitImport(preview)
            let settled = try await store.snapshot(on: day(2))
            #expect(settled.cashFen == 497_150 && settled.todayExpenseFen == 2_850 && settled.entries.count == 1)
            #expect(settled.fundItems.first?.events.first?.automatic == true && settled.accounts.first?.heldFen == 0)
            let again = try await store.previewImport(document)
            #expect(again.duplicates == 1 && again.importCount == 0)
            try await store.undoImport(batch)
            let undone = try await store.snapshot(on: day(2))
            #expect(undone.cashFen == 497_150 && undone.todayExpenseFen == 0 && undone.accounts.first?.heldFen == 2_850)
            let old = try await store.previewImport(document)
            try await store.updateFund(id: fund, action: .released)
            await #expect(throws: ImportError.stale) { try await store.commitImport(old) }
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func statementReplacesCardHoldAndConfirmsOnlySuccessfulReturns() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let initial = try await store.snapshot()
            let bank = try #require(initial.accounts.first?.id)
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, limitFen: 10_000, statementDay: 10, paymentDay: 20,
                payFromID: bank, date: day(1))
            try await store.trackFunds(
                kind: .preauthorization, accountID: card, merchant: "旅店", amountFen: 10_000,
                provider: .alipay, order: "HOTEL01", date: day(2))
            let rows = [
                "2025-01-03 08:00:00,旅店,支出,80,花呗,支付成功,HOTEL01",
                "2025-01-03 08:10:00,车站,支出,20,花呗,成功,RAIL01",
            ]
            let preview = try await store.previewImport(statement(rows, source: .alipay))
            #expect(preview.settlementCount == 1 && preview.newCount == 2 && preview.expenseFen == 10_000)
            try await store.commitImport(preview)
            let charged = try await store.snapshot(on: day(3))
            let original = try #require(charged.entries.first { $0.memo == "旅店" })
            #expect(charged.creditDebtFen == 10_000 && charged.plan.projection?.discretionaryFen == 490_000)
            let refund = try await store.trackFunds(
                kind: .refund, accountID: card, merchant: "旅店", amountFen: 3_000, expenseID: original.id,
                provider: .alipay, order: "BACK01", date: day(4))
            let refundRows = [
                "2025-01-04 08:01:00,旅店,收入,30,花呗,退款处理中,BACK01",
                "2025-01-04 14:30:00,旅店,收入,30,花呗,退款成功,BACK01",
            ]
            let returned = try await store.previewImport(statement(refundRows, source: .alipay))
            #expect(returned.skipped == 1 && returned.settlementCount == 1 && returned.incomeFen == 0)
            #expect(returned.expenseFen == 0 && returned.items.first?.settlement?.itemID == refund)
            let batch = try await store.commitImport(returned)
            let after = try await store.snapshot(on: day(3))
            #expect(after.cashFen == 500_000 && after.creditDebtFen == 7_000 && after.todayExpenseFen == 7_000)
            #expect(after.fundItems.allSatisfy { !$0.isOpen } && after.imports.pending.isEmpty)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
            try await store.undoImport(batch)
            let undone = try await store.snapshot(on: day(3))
            #expect(undone.creditDebtFen == 10_000 && undone.fundItems.first { $0.id == refund }?.isOpen == true)
        }
    }

    @MainActor @Test func walletAndBankExportsConsumeOneReservation() async throws {
        let fixture = try await RulesFixture()
        defer { fixture.finish() }
        let account = try #require(fixture.data.accounts.first { $0.name == "工资卡" })
        let date = try day(2)
        try await fixture.ledger.save { store in
            try await store.trackFunds(
                kind: .expense, accountID: account.id, merchant: "云朵面馆", amountFen: 2_850,
                provider: .wechat, order: "WX001", date: date)
        }
        let before = try fixture.data
        let bank = try statement(
            ["2025-01-02 12:32:40,财付通-微信支付-云朵面馆,支出,28.50,工资卡,成功,BANK01"], source: .bank)
        let wallet = try statement([AgentTestLedger.lunch])
        let plan = try await fixture.ledger.previewReconciliation([bank, wallet])
        #expect(plan.newCount == 1 && plan.matches == 1 && plan.pending == 0)
        try await fixture.ledger.commitReconciliation(plan)
        let after = try fixture.data
        let transaction = try #require(after.fundItems.first?.events.first?.transactionID)
        #expect(after.cashFen == before.cashFen && after.imports.linked[transaction]?.count == 2)
        #expect(after.fundItems.first?.isOpen == false && after.entries.count == before.entries.count + 1)
    }

    @Test func releasingOrSettlingAReservationMovesCashOnlyOnce() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let initial = try await store.snapshot()
            let bank = try #require(initial.accounts.first?.id)
            let id = try await store.trackFunds(
                kind: .preauthorization, accountID: bank, merchant: "酒店", amountFen: 50_000,
                expectedOn: "2025-01-03", date: day(2))
            try await store.updateFund(id: id, action: .processing, date: day(3))
            let held = try await store.snapshot(on: day(4))
            #expect(held.accounts.first?.balanceFen == 500_000 && held.cashFen == 450_000)
            #expect(held.fundItems.first?.isOverdue(on: "2025-01-04") == true && held.entries.isEmpty)
            let request = UUID()
            let charge = try await store.settleFund(id: id, amountFen: 37_000, requestID: request, date: day(4))
            let retry = try await store.settleFund(id: id, amountFen: 37_000, requestID: request, date: day(4))
            #expect(charge == retry)
            let settled = try await store.snapshot(on: day(4))
            #expect(settled.cashFen == 463_000 && settled.todayExpenseFen == 37_000)
            #expect(settled.accounts.first?.heldFen == 0 && settled.fundItems.first?.isOpen == false)
            try await store.reverse(transactionID: charge)
            let undone = try await store.snapshot()
            #expect(undone.cashFen == 450_000 && undone.fundItems.first?.isOpen == true)
            try await store.updateFund(id: id, action: .released)
            let released = try await store.snapshot()
            #expect(released.cashFen == 500_000 && released.accounts.first?.heldFen == 0)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func paidDepositsAreRecoverableAndOnlyTheRetainedPartIsSpending() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let initial = try await store.snapshot()
            let bank = try #require(initial.accounts.first?.id)
            let id = try await store.trackFunds(
                kind: .deposit, accountID: bank, merchant: "租车押金", amountFen: 30_000, date: day(2))
            let held = try await store.snapshot(on: day(2))
            #expect(held.cashFen == 470_000 && held.netFundsFen == 500_000 && held.paidDepositFen == 30_000)
            #expect(held.accounts.first?.heldFen == 0 && held.entries.isEmpty && held.todayExpenseFen == 0)
            let penalty = try await store.settleFund(id: id, amountFen: 4_000, date: day(3))
            let final = try await store.snapshot(on: day(3))
            #expect(final.entries.count == 1 && final.todayExpenseFen == 4_000 && final.paidDepositFen == 0)
            #expect(final.cashFen == 496_000 && final.netFundsFen == 496_000)
            try await store.reverse(transactionID: penalty)
            let restored = try await store.snapshot()
            #expect(restored.cashFen == 470_000 && restored.paidDepositFen == 30_000)
            try await store.updateFund(id: id, action: .released)
            let returned = try await store.snapshot()
            #expect(returned.cashFen == 500_000 && returned.entries.filter { !$0.isReversed }.isEmpty)
            let another = try await store.trackFunds(
                kind: .deposit, accountID: bank, merchant: "已付押金", amountFen: 10_000, date: day(5))
            let fee = try await store.record(.init(kind: .expense, amountFen: 2_500, accountID: bank), date: day(6))
            try await store.settleFund(id: another, amountFen: 2_500, existingEntryID: fee)
            let linked = try await store.snapshot(on: day(6))
            #expect(linked.cashFen == 497_500 && linked.todayExpenseFen == 2_500 && linked.paidDepositFen == 0)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func incomeAndPartialRefundsOnlyCountWhenReceived() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let initial = try await store.snapshot()
            let bank = try #require(initial.accounts.first?.id)
            let income = try await store.trackFunds(
                kind: .income, accountID: bank, merchant: "补贴", amountFen: 2_000, date: day(2))
            let purchase = try await store.record(
                .init(kind: .expense, amountFen: 10_000, accountID: bank), date: day(2))
            let held = try await store.trackFunds(
                kind: .hold, accountID: bank, merchant: "退货", amountFen: 10_000, date: day(2))
            let refund = try await store.trackFunds(
                kind: .refund, accountID: bank, merchant: "退货", amountFen: 6_000, expenseID: purchase, date: day(3))
            try await store.updateFund(id: refund, action: .processing, date: day(3))
            try await store.settleFund(id: held, amountFen: 10_000, existingEntryID: purchase)
            let pending = try await store.snapshot(on: day(2))
            #expect(pending.cashFen == 490_000 && pending.todayExpenseFen == 10_000)
            await #expect(throws: FundError.self) { try await store.reverse(transactionID: purchase) }
            let entry = try await store.record(.init(kind: .income, amountFen: 2_000, accountID: bank), date: day(3))
            try await store.settleFund(id: income, amountFen: 2_000, existingEntryID: entry)
            try await store.settleFund(id: refund, amountFen: 1_500, date: day(4))
            await #expect(throws: FundError.self) {
                try await store.settleFund(id: refund, amountFen: 5_000, date: day(5))
            }
            let last = try await store.settleFund(id: refund, amountFen: 4_500, date: day(5))
            let done = try await store.snapshot(on: day(2))
            #expect(
                done.cashFen == 498_000 && done.todayExpenseFen == 4_000 && !done.fundItems.contains(where: \.isOpen))
            try await store.reverse(transactionID: last)
            let partial = try await store.snapshot(on: day(2))
            #expect(partial.cashFen == 493_500 && partial.todayExpenseFen == 8_500)
            #expect(partial.fundItems.first { $0.id == refund }?.remainingFen == 4_500)
            try await store.updateFund(id: refund, action: .failed)
            let closed = try await store.snapshot()
            #expect(closed.cashFen == 493_500 && !closed.fundItems.contains(where: \.isOpen))
        }
    }

    @Test func creditAuthorizationReservesCapacityAndConfirmedChargesReplaceTheEstimate() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let initial = try await store.snapshot()
            let bank = try #require(initial.accounts.first?.id)
            let card = try await store.addCreditAccount(
                name: "信用卡", kind: .creditCard, limitFen: 10_000, statementDay: 10, paymentDay: 20,
                payFromID: bank, date: day(1))
            let id = try await store.trackFunds(
                kind: .preauthorization, accountID: card, merchant: "酒店", amountFen: 10_000, date: day(2))
            let held = try await store.snapshot(on: day(3))
            #expect(held.creditAccounts.first?.purchaseCapacityFen == 0 && held.creditDebtFen == 0)
            #expect(held.plan.projection?.discretionaryFen == 500_000)
            try await store.updateFund(id: id, action: .processing, date: day(3))
            let processing = try await store.snapshot(on: day(3))
            #expect(processing.plan.projection?.discretionaryFen == 490_000 && processing.creditDebtFen == 0)
            let charge = try await store.settleFund(id: id, amountFen: 9_000, date: day(4))
            let paid = try await store.snapshot(on: day(4))
            #expect(paid.creditDebtFen == 9_000 && paid.plan.projection?.discretionaryFen == 491_000)
            #expect(paid.creditAccounts.first?.purchaseCapacityFen == 1_000 && paid.cashFen == 500_000)
            try await store.trackFunds(
                kind: .refund, accountID: card, merchant: "酒店", amountFen: 3_000, expenseID: charge, date: day(5))
            try await store.refund(expenseID: charge, amountFen: 3_000, date: day(6))
            let returned = try await store.snapshot(on: day(4))
            #expect(returned.creditDebtFen == 6_000 && returned.plan.projection?.discretionaryFen == 494_000)
            #expect(!returned.fundItems.contains(where: \.isOpen) && returned.todayExpenseFen == 6_000)
        }
    }
}
