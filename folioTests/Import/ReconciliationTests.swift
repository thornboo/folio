import Foundation
import Testing

@testable import folio

struct ReconciliationTests {
    private let coffee = "2025-01-02 09:00:00,早安咖啡,支出,16.80,工资卡,成功,A01"

    private func ledger(_ body: (LedgerStore, String, URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("ledger.sqlite")
        let store = try await LedgerStore.open(at: url)
        let start = try #require(CreditCycle.date("2025-01-01"))
        let bank = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000, date: start)
        try await body(store, bank, url)
        try await store.close()
    }

    private func document(_ rows: String, _ source: StatementSource = .alipay, alias: String = "") throws
        -> StatementDocument
    {
        let header = "交易时间,商户,收支,金额,支付方式,交易状态,流水号\n"
        return try StatementReader.decode(
            Data((header + rows).utf8), format: "csv", preferredSource: source, alias: alias)
    }

    @Test func previewIsReadOnlyAndReplaySurvivesRelaunchAndUndo() async throws {
        try await ledger { store, _, url in
            let file = try document(
                """
                \(coffee)
                \(coffee)
                2025-01-02 10:00:00,公交,支出,5,工资卡,失败,A02
                2025-01-02 11:00:00,转账,支出,10,工资卡,成功,A03
                2025-01-02 12:00:00,面馆,支出,7,工资卡,成功,
                2025-01-02 13:00:00,工资代发,收入,200,工资卡,成功,A04
                """)
            let date = try #require(file.lines.first?.date)
            let preview = try await store.previewImport(file)
            #expect(preview.newCount == 2 && preview.duplicates == 1 && preview.skipped == 1)
            #expect(preview.expenseFen == 1680 && preview.incomeFen == 20000 && preview.reviewCount == 2)
            let before = try await store.snapshot()
            #expect(before.entries.isEmpty && before.imports.batches.isEmpty && before.cashFen == 500_000)
            let batch = try await store.commitImport(preview)
            try await store.close()
            let reopened = try await LedgerStore.open(at: url)
            let saved = try await reopened.snapshot(on: date)
            #expect(saved.cashFen == 518_320 && saved.todayExpenseFen == 1680)
            #expect(saved.imports.pending.count == 2 && saved.imports.batches.first?.added == 2)
            let again = try await reopened.previewImport(file)
            #expect(again.duplicates == 5 && again.importCount == 0)
            await #expect(throws: ImportError.noChanges) { _ = try await reopened.commitImport(again) }
            let request = UUID()
            let plan = try await reopened.retainedImportEntries(batch)
            #expect(plan.isEmpty)
            try await reopened.undoImport(batch, requestID: request, expectedRetained: plan)
            try await reopened.undoImport(batch, requestID: request, expectedRetained: plan)
            await #expect(throws: ImportError.stale) { _ = try await reopened.retainedImportEntries(batch) }
            let undone = try await reopened.snapshot(on: date)
            #expect(undone.entries.allSatisfy(\.isReversed) && undone.cashFen == 500_000 && undone.todayExpenseFen == 0)
            #expect(undone.imports.pending.isEmpty && undone.imports.linked.isEmpty)
            let restored = try await reopened.previewImport(file)
            #expect(restored.items == preview.items)
            try await reopened.commitImport(restored)
            let after = try await reopened.snapshot(on: date)
            #expect(after.cashFen == saved.cashFen && after.todayExpenseFen == saved.todayExpenseFen)
            #expect(after.imports.pending.count == 2 && after.imports.batches.count == 2)
            try await reopened.close()
        }
    }

    @Test func walletAndBankEvidenceShareOneExpenseAndUndoKeepsSupportedEntries() async throws {
        try await ledger { store, _, _ in
            let first = try await store.previewImport(document(coffee))
            let owner = try await store.commitImport(first)
            let second = try document("2025-01-02 09:00:30,早安咖啡,支出,16.80,工资卡,成功,B01", .bank)
            let match = try await store.previewImport(second)
            try #require(match.matchedCount == 1 && match.newCount == 0 && match.expenseFen == 0)
            let support = try await store.commitImport(match)
            let linked = try await store.snapshot(on: second.lines[0].date)
            let id = try #require(linked.entries.first?.id)
            #expect(linked.imports.linked[id]?.count == 2 && linked.entries.count == 1)
            #expect(linked.cashFen == 498_320 && linked.todayExpenseFen == 1680)
            let plan = try await store.retainedImportEntries(owner)
            #expect(plan == [id])
            #expect(try await store.retainedImportEntries(support).isEmpty)
            try await store.undoImport(owner, expectedRetained: plan)
            let retained = try await store.snapshot()
            #expect(retained.cashFen == 498_320 && retained.imports.linked[id]?.count == 1)
            #expect(retained.imports.batches.first(where: { $0.id == owner })?.retained == 1)
            try await store.undoImport(support)
            let final = try await store.snapshot()
            #expect(final.cashFen == 498_320 && final.imports.linked.isEmpty)
            #expect(try await store.previewImport(document(coffee)).items.first?.decision == .review(.candidate))
        }
    }

    @Test func conflictingChangesCanNeverRewriteMoneyAndOtherAliasesRequireReview() async throws {
        try await ledger { store, bank, _ in
            try await store.commitImport(store.previewImport(document(coffee)))
            let revised = try document(coffee.replacingOccurrences(of: "16.80", with: "26.80"))
            let candidate = try await store.previewImport(document(coffee, alias: "个人"))
            #expect(candidate.items.first?.decision == .review(.candidate))
            let conflict = try await store.previewImport(revised)
            try #require(conflict.items.first?.decision == .review(.conflict))
            try await store.commitImport(conflict)
            let state = try await store.snapshot()
            let pending = try #require(state.imports.pending.first)
            await #expect(throws: ImportError.conflict) {
                try await store.resolveImport(pending, as: .record(.expense, account: bank, category: nil))
            }
            let request = UUID()
            try await store.resolveImport(pending, as: .ignore, requestID: request)
            try await store.resolveImport(pending, as: .ignore, requestID: request)
            await #expect(throws: LedgerError.mismatchedRetry) {
                try await store.resolveImport(pending, as: .match("x"), requestID: request)
            }
            let final = try await store.snapshot()
            #expect(final.imports.pending.isEmpty && final.entries.count == 1 && final.cashFen == 498_320)
            #expect(try await store.previewImport(revised).duplicates == 1)
        }
    }

    @Test func crossMidnightAndAmbiguousCandidatesAreNeverAutoMerged() async throws {
        try await ledger { store, _, _ in
            let night = try document(coffee.replacingOccurrences(of: "09:00:00", with: "23:59:50"))
            try await store.commitImport(store.previewImport(night))
            let nextDay = try document("2025-01-03 00:00:10,早安咖啡,支出,16.80,工资卡,成功,B01", .bank)
            #expect(try await store.previewImport(nextDay).items.first?.decision == .review(.candidate))
            let pair = try document(
                """
                2025-01-02 23:59:50,早安咖啡,支出,16.80,工资卡,成功,B01
                2025-01-02 23:59:53,早安咖啡,支出,16.80,工资卡,成功,B02
                """, .bank)
            #expect(try await store.previewImport(pair).reviewCount == 2)
        }
    }

    @Test func bankChannelsAndPendingEvidenceRequireIndependentProof() async throws {
        try await ledger { store, _, _ in
            let wallet = try document(coffee)
            let bank = "2025-01-02 09:00:30,支付宝-早安咖啡,支出,16.80,工资卡,成功,B01"
            let pending = try await store.commitImport(store.previewImport(wallet, options: .init(reviewAll: true)))
            #expect(try await store.previewImport(document(bank, .bank)).reviewCount == 1)
            try await store.undoImport(pending)
            try await store.commitImport(store.previewImport(wallet))
            let identical = try await store.previewImport(document(bank + "\n" + bank, .bank))
            #expect(identical.matchedCount == 1 && identical.duplicates == 1 && identical.newCount == 0)
            let wrongChannel = bank.replacingOccurrences(of: "支付宝", with: "财付通-微信支付")
            let delayed = bank.replacingOccurrences(of: "01-02", with: "01-03")
            #expect(try await store.previewImport(document(wrongChannel, .bank)).reviewCount == 1)
            #expect(try await store.previewImport(document(delayed, .bank)).reviewCount == 1)
        }
    }

    @Test func suggestionsOnlyUseActiveUnambiguousLocalDecisions() async throws {
        try await ledger { store, bank, _ in
            let first = try document(coffee.replacingOccurrences(of: "工资卡", with: "储蓄卡(1234)"))
            let options = ImportOptions(accounts: ["储蓄卡(1234)": bank], categories: [2: "购物"])
            let batch = try await store.commitImport(store.previewImport(first, options: options))
            let next = try document("2025-01-03 08:00:00,早安咖啡,支出,9.90,储蓄卡(1234),成功,A02")
            let suggested = try await store.previewImport(next)
            #expect(suggested.accounts["储蓄卡(1234)"] == bank && suggested.items.first?.category == "购物")
            #expect(suggested.newCount == 1)
            let cleared = try await store.previewImport(next, options: .init(accounts: ["储蓄卡(1234)": ""]))
            #expect(cleared.items.first?.decision == .review(.missingAccount))
            try await store.undoImport(batch)
            let forgotten = try await store.previewImport(next)
            #expect(forgotten.accounts.isEmpty && forgotten.items.first?.category == "餐饮")
        }
    }

    @Test func summaryTextCannotSupplyOrInheritAMerchantDecision() async throws {
        try await ledger { store, _, _ in
            let named = try document("2025-01-02 08:00:00,云朵小铺,支出,8.50,工资卡,成功,NAMED-1")
            let option = ImportOptions(categories: [2: "出差"])
            _ = try await store.commitImport(store.previewImport(named, options: option))
            let csv = """
                交易时间,交易场所,收支,金额,支付方式,交易状态,流水号
                2025-01-03 08:30:00,云朵小铺,支出,6.90,工资卡,成功,SUMMARY-1
                2025-01-04 08:30:00,青禾小铺,支出,9.90,工资卡,成功,SUMMARY-2
                """
            let summary = try StatementReader.decode(Data(csv.utf8), format: "csv", preferredSource: .alipay)
            let preview = try await store.previewImport(summary, options: .init(categories: [3: "会议"]))
            #expect(preview.items.first?.line.identifiedMerchant == false)
            #expect(preview.items.first?.category == nil)
            _ = try await store.commitImport(preview)
            let next = try document("2025-01-05 08:00:00,青禾小铺,支出,1.50,工资卡,成功,NAMED-2")
            let proposed = try await store.previewImport(next)
            #expect(proposed.items.first?.category == nil)
        }
    }

    @Test func settlingAnExistingBillAndReversingReopensBothBillAndReview() async throws {
        try await ledger { store, bank, _ in
            let id = try await store.addBill(name: "已订餐费", amountFen: 1680, dueOn: "2025-01-02", accountID: bank)
            let preview = try await store.previewImport(document(coffee))
            try #require(preview.items.first?.decision == .review(.bill))
            try await store.commitImport(preview)
            let state = try await store.snapshot()
            let pending = try #require(state.imports.pending.first)
            let bill = try #require(state.plan.bills.first { $0.id == id })
            try await store.resolveImport(pending, as: .record(.expense, account: bank, category: "餐饮", bill: bill))
            let paid = try await store.snapshot()
            let entry = try #require(paid.entries.first)
            #expect(entry.linkedBill?.id == id && paid.plan.bills.isEmpty && paid.cashFen == 498_320)
            try await store.reverse(transactionID: entry.id)
            let reversed = try await store.snapshot()
            #expect(reversed.imports.pending.first?.reason == .reversed && reversed.imports.linked.isEmpty)
            #expect(reversed.cashFen == 500_000 && reversed.plan.bills.first?.id == id)
            await #expect(throws: ImportError.stale) { try await store.resolveImport(pending, as: .ignore) }
        }
    }

    @Test func realTransferOnlyMovesCashBetweenAccounts() async throws {
        try await ledger { store, bank, _ in
            let other = try await store.addAccount(
                name: "零钱", kind: .wallet, openingFen: 0, date: CreditCycle.date("2025-01-01"))
            let file = try document("2025-01-02 12:00:00,充值,支出,10,工资卡,成功,A11", .wechat)
            let batch = try await store.commitImport(store.previewImport(file))
            let state = try await store.snapshot()
            let pending = try #require(state.imports.pending.first)
            try await store.resolveImport(pending, as: .transfer(from: bank, to: other))
            let moved = try await store.snapshot(on: pending.line.date)
            #expect(moved.accounts.map(\.balanceFen) == [499_000, 1000])
            #expect(moved.cashFen == 500_000 && moved.todayExpenseFen == 0)
            try await store.undoImport(batch)
            let restored = try await store.snapshot()
            #expect(restored.accounts.map(\.balanceFen) == [500_000, 0])
        }
    }

    @Test func paymentAgainstActualHuabeiStatementDoesNotCountAsSpendingAgain() async throws {
        try await ledger { store, bank, _ in
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 1, paymentDay: 10,
                payFromID: bank, date: CreditCycle.date("2025-01-01"))
            let file = try document(coffee.replacingOccurrences(of: "工资卡", with: "花呗"))
            try await store.commitImport(store.previewImport(file))
            let close = try #require(CreditCycle.date("2025-02-01"))
            let due = try #require(CreditCycle.date("2025-02-10"))
            let statement = try await store.closeStatement(
                accountID: card, closesOn: close, dueOn: due, reportedFen: 1680)
            let payment = try document("2025-02-02 12:00:00,花呗还款,支出,16.80,工资卡,成功,B02", .bank)
            let batch = try await store.commitImport(store.previewImport(payment))
            let state = try await store.snapshot()
            let pending = try #require(state.imports.pending.first)
            await #expect(throws: ImportError.invalidChoice) {
                try await store.resolveImport(pending, as: .record(.expense, account: bank, category: nil))
            }
            try await store.resolveImport(pending, as: .repay(from: bank, statement: statement))
            let paid = try await store.snapshot(on: pending.line.date)
            #expect(paid.cashFen == 498_320 && paid.creditDebtFen == 0 && paid.todayExpenseFen == 0)
            try await store.undoImport(batch)
            let restored = try await store.snapshot()
            #expect(restored.cashFen == 500_000 && restored.creditDebtFen == 1680)
        }
    }

    @Test func cashRefundRestoresPrincipalWithoutBecomingIncome() async throws {
        try await ledger { store, bank, _ in
            let purchase = try document(coffee)
            let owner = try await store.commitImport(store.previewImport(purchase))
            let file = try document(
                """
                2025-01-03 10:00:00,早安咖啡退款,收入,6.80,工资卡,退款成功,A05
                2025-01-03 12:00:00,早安咖啡退款,收入,11.00,工资卡,退款成功,A06
                """)
            let batch = try await store.commitImport(store.previewImport(file))
            let before = try await store.snapshot()
            let original = try #require(before.entries.first)
            let small = try #require(before.imports.pending.first { $0.line.amountFen == 680 })
            let excessive = try #require(before.imports.pending.first { $0.line.amountFen == 1100 })
            await #expect(throws: ImportError.invalidChoice) {
                try await store.resolveImport(small, as: .record(.income, account: bank, category: nil))
            }
            try await store.resolveImport(small, as: .refund(expense: original.id))
            let returned = try await store.snapshot(on: original.occurredAt)
            #expect(returned.todayExpenseFen == 1000 && returned.cashFen == 499_000)
            #expect(returned.entries.first?.kind == .refund && returned.entries.last?.refundedFen == 680)
            await #expect(throws: LedgerError.dependentRefund) {
                _ = try await store.reverse(transactionID: original.id)
            }
            await #expect(throws: ImportError.invalidChoice) {
                try await store.resolveImport(excessive, as: .refund(expense: original.id))
            }
            #expect(try await store.retainedImportEntries(owner) == [original.id])
            #expect(try await store.retainedImportEntries(batch).isEmpty)
            try await store.undoImport(batch, expectedRetained: [])
            #expect(try await store.retainedImportEntries(owner).isEmpty)
            let undone = try await store.snapshot(on: original.occurredAt)
            #expect(undone.todayExpenseFen == 1680 && undone.cashFen == 498_320 && undone.imports.pending.isEmpty)
        }
    }
}

extension ReconciliationTests {
    @Test func revisedOrderNeedsAnExplicitDecisionAndNeverHasTwoLiveVersions() async throws {
        try await ledger { store, bank, _ in
            let old = try document(coffee)
            let revised = try document(coffee.replacingOccurrences(of: "16.80", with: "17.20"))
            let first = try await store.commitImport(store.previewImport(old))
            try await store.undoImport(first)
            let proposed = try await store.previewImport(revised)
            #expect(proposed.items.first?.decision == .review(.conflict))
            try await store.commitImport(proposed)
            let item = try #require(try await store.snapshot().imports.pending.first)
            try await store.resolveImport(item, as: .record(.expense, account: bank, category: "餐饮"))
            let state = try await store.snapshot()
            #expect(state.cashFen == 498_280)
            let retry = try await store.previewImport(old)
            #expect(retry.items.first?.decision == .review(.conflict))
            try await store.commitImport(retry)
            let blocked = try #require(try await store.snapshot().imports.pending.first)
            #expect(blocked.acceptedVersionFen == 1720)
            await #expect(throws: ImportError.conflict) {
                try await store.resolveImport(blocked, as: .record(.expense, account: bank, category: nil))
            }
        }
    }

    @Test func onlyOneVersionOfACollisionCanBeChosenEvenFromStaleReviews() async throws {
        try await ledger { store, bank, _ in
            let file = try document(coffee + "\n" + coffee.replacingOccurrences(of: "16.80", with: "100"))
            try await store.commitImport(store.previewImport(file))
            let events = try await store.snapshot().imports.pending
            try #require(events.count == 2)
            let choice = ImportResolution.record(.expense, account: bank, category: nil)
            try await store.resolveImport(events[0], as: choice)
            await #expect(throws: ImportError.conflict) { try await store.resolveImport(events[1], as: choice) }
            let state = try await store.snapshot()
            #expect(state.entries.count == 1 && state.cashFen == 500_000 - events[0].line.amountFen)
        }
    }

    @Test func differentReliableOrdersCannotCollapseIntoOnePurchase() async throws {
        try await ledger { store, _, _ in
            let file = try document(coffee + "\n" + coffee.replacingOccurrences(of: "A01", with: "A02"))
            try await store.commitImport(store.previewImport(file, options: .init(deferred: [3])))
            let state = try await store.snapshot()
            let pending = try #require(state.imports.pending.first)
            let id = try #require(state.entries.first?.id)
            await #expect(throws: ImportError.invalidChoice) { try await store.resolveImport(pending, as: .match(id)) }
        }
    }

    @Test func unlinkingOnlyOneSourceReopensTheObservationWithoutReversingCash() async throws {
        try await ledger { store, _, _ in
            try await store.commitImport(store.previewImport(document(coffee)))
            try await store.commitImport(store.previewImport(document(coffee, .bank)))
            let state = try await store.snapshot()
            let id = try #require(state.entries.first?.id)
            let bank = try #require(state.imports.linked[id]?.first { $0.source == .bank })
            let key = UUID()
            try await store.unlinkImport(bank, requestID: key)
            try await store.unlinkImport(bank, requestID: key)
            let unlinked = try await store.snapshot()
            #expect(unlinked.cashFen == 498_320 && unlinked.imports.linked[id]?.count == 1)
            let pending = try #require(unlinked.imports.pending.first)
            try await store.resolveImport(pending, as: .match(id))
            await #expect(throws: ImportError.stale) { try await store.unlinkImport(bank) }
            let final = try await store.snapshot()
            #expect(final.cashFen == 498_320 && final.imports.linked[id]?.count == 2)
        }
    }

    @Test func refundsRequireAnEarlierPurchaseAndCannotBeOutgoing() async throws {
        try await ledger { store, _, _ in
            try await store.commitImport(store.previewImport(document(coffee)))
            let file = try document(
                """
                2025-01-02 08:00:00,退款,收入,6.80,工资卡,退款成功,A02
                2025-01-02 10:00:00,退款,支出,6.80,工资卡,退款成功,A03
                """)
            try await store.commitImport(store.previewImport(file))
            let state = try await store.snapshot()
            let id = try #require(state.entries.first?.id)
            try #require(state.imports.pending.count == 2)
            for event in state.imports.pending {
                await #expect(throws: ImportError.invalidChoice) {
                    try await store.resolveImport(event, as: .refund(expense: id))
                }
            }
        }
    }

    @Test(arguments: [false, true])
    func cashReturnsAreOnlyCountedOnceRegardlessOfFileOrder(bankFirst: Bool) async throws {
        try await ledger { store, _, _ in
            try await store.commitImport(store.previewImport(document(coffee)))
            let refund = try document("2025-01-03 08:00:00,早安咖啡,收入,6.80,工资卡,退款成功,A02")
            let credit = try document("2025-01-03 08:00:00,早安咖啡,收入,6.80,工资卡,已入账,B02", .bank)
            if bankFirst { try await store.commitImport(store.previewImport(credit)) }
            try await store.commitImport(store.previewImport(refund))
            let state = try await store.snapshot()
            let id = try #require(state.entries.first(where: { $0.kind == .expense })?.id)
            let pending = try #require(state.imports.pending.first)
            if bankFirst {
                await #expect(throws: ImportError.possibleReturn) {
                    try await store.resolveImport(pending, as: .refund(expense: id))
                }
                let income = try #require(state.entries.first(where: { $0.kind == .income }))
                try await store.reverse(transactionID: income.id)
            }
            try await store.resolveImport(pending, as: .refund(expense: id))
            if !bankFirst {
                let bank = try await store.previewImport(credit)
                #expect(bank.items.first?.decision == .review(.candidate))
                try await store.commitImport(bank)
            }
            let after = try await store.snapshot()
            let supporting = try #require(after.imports.pending.first)
            let returned = try #require(after.entries.first(where: { $0.kind == .refund }))
            try await store.resolveImport(supporting, as: .match(returned.id))
            let final = try await store.snapshot()
            #expect(final.cashFen == 499_000 && final.imports.linked[returned.id]?.count == 2)
        }
    }

    @Test func handlesABatchOfSmallPurchasesWithDistinctIDsAndOneCreditCeiling() async throws {
        try await ledger { store, bank, _ in
            try await store.addCreditAccount(
                name: "花呗", kind: .payLater, limitFen: 12_000, statementDay: 1, paymentDay: 10,
                payFromID: bank, date: CreditCycle.date("2025-01-01"))
            let rows = (0..<300).map { index in
                "2025-01-02 09:00:00,便利店,支出,1.00,\(index.isMultiple(of: 2) ? "工资卡" : "花呗"),成功,order-\(index)"
            }
            let file = try document(rows.joined(separator: "\n"))
            let preview = try await store.previewImport(file)
            #expect(preview.newCount == 270 && preview.reviewCount == 30)
            let batch = try await store.commitImport(preview)
            let after = try await store.snapshot(on: file.lines[0].date)
            #expect(after.todayExpenseFen == 27_000 && after.cashFen == 485_000 && after.creditDebtFen == 12_000)
            try await store.undoImport(batch)
            let done = try await store.snapshot(on: file.lines[0].date)
            #expect(done.todayExpenseFen == 0 && done.cashFen == 500_000 && done.creditDebtFen == 0)
        }
    }
}

extension ReconciliationTests {
    @Test func batchTotalOverflowAlsoRollsBackEarlierSafeRows() async throws {
        try await ledger { store, _, _ in
            try await store.addAccount(name: "现金", kind: .cash, openingFen: Int64.max - 500_000)
            let file = try document(
                """
                2025-01-02 09:00:00,早安咖啡,支出,1.00,工资卡,成功,A01
                2025-01-02 11:00:00,工资代发,收入,2.00,工资卡,成功,A02
                """)
            let batch = try await store.previewImport(file)
            try #require(batch.newCount == 2)
            await #expect(throws: (any Error).self) { _ = try await store.commitImport(batch) }
            let after = try await store.snapshot()
            #expect(after.cashFen == Int64.max && after.entries.isEmpty && after.imports.batches.isEmpty)
        }
    }
}

extension ReconciliationTests {
    @Test func openingSnapshotIncludesTheCutoffButNotLaterMovements() async throws {
        try await ledger { store, bank, url in
            let file = try document(
                """
                2025-01-02 09:00:00,早餐,支出,20.00,生活卡,成功,D01
                2025-01-02 12:00:00,报销,收入,5.00,生活卡,成功,D02
                2025-01-02 12:00:01,公交,支出,3.00,生活卡,成功,D03
                2025-01-02 11:00:00,超市,支出,10.00,花呗,成功,D04
                """)
            let cutoff = file.lines[1].date
            let card = try await store.addAccount(
                name: "生活卡", kind: .bank, openingFen: 100_000, date: cutoff, basis: .current)
            try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 1, paymentDay: 10,
                openingDebtFen: 1_000, date: cutoff, basis: .current)
            let initial = try await store.previewImport(file)
            #expect(
                initial.items.map(\.decision) == [
                    .review(.beforeOpening), .review(.beforeOpening), .post, .review(.beforeOpening),
                ])
            let preview = try await store.previewImport(file, options: .init(includeHistory: true))
            #expect(preview.historyCount == 2 && preview.reviewCount == 1)
            let batch = try await store.commitImport(preview)
            let snapshot = try await store.snapshot(on: cutoff)
            #expect(snapshot.accounts.first { $0.id == card }?.balanceFen == 99_700)
            #expect(snapshot.todayExpenseFen == 2_300 && snapshot.creditDebtFen == 1_000)
            #expect(snapshot.entries.count { $0.historical } == 2)
            await #expect(throws: LedgerError.beforeOpening) {
                try await store.record(
                    EntryDraft(kind: .transfer, amountFen: 100, accountID: bank, destinationID: card), date: cutoff)
            }
            try await store.undoImport(batch)
            let undo = try await store.snapshot(on: cutoff)
            #expect(undo.cashFen == 600_000 && undo.todayExpenseFen == 0 && undo.creditDebtFen == 1_000)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func earlierCashActivityOnlyAddsHistoryWhenExplicitlySelected() async throws {
        try await ledger { store, bank, _ in
            let file = try document(
                """
                2024-12-30 09:00:00,早安咖啡,支出,16.80,工资卡,成功,A01
                2024-12-30 10:00:00,工资代发,收入,20,工资卡,成功,A02
                2024-12-30 11:00:00,早安咖啡,支出,10.00,花呗,成功,A03
                2025-01-01 12:00:00,地铁,支出,3.00,工资卡,成功,A04
                """)
            try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 1, paymentDay: 10,
                payFromID: bank, date: CreditCycle.date("2025-01-01"))
            let initial = try await store.previewImport(file)
            #expect(initial.reviewCount == 3 && initial.historyCount == 0)
            let preview = try await store.previewImport(file, options: .init(includeHistory: true))
            #expect(preview.historyCount == 2 && preview.newCount == 3 && preview.reviewCount == 1)
            let receipt = try await store.commitImport(preview)
            let day = file.lines[0].date
            let saved = try await store.snapshot(on: day)
            #expect(saved.cashFen == 499_700 && saved.creditDebtFen == 0 && saved.todayExpenseFen == 1680)
            #expect(saved.entries.count { $0.historical } == 2)
            let oldCredit = try #require(saved.imports.pending.first)
            let card = try #require(saved.creditAccounts.first?.id)
            await #expect(throws: LedgerError.invalidAccount) {
                try await store.resolveImport(
                    oldCredit, as: .record(.expense, account: card, category: nil, historical: true))
            }
            try await store.undoImport(receipt)
            let undone = try await store.snapshot(on: day)
            #expect(undone.cashFen == 500_000 && undone.todayExpenseFen == 0)
        }
    }

    @Test func onlyExplicitReviewCanBackfillMissingOrderNumbersBeforeOpening() async throws {
        try await ledger { store, bank, _ in
            let file = try document("2024-12-31 09:00:00,早餐,支出,5,工资卡,成功,")
            try await store.commitImport(store.previewImport(file))
            let item = try #require(try await store.snapshot().imports.pending.first)
            await #expect(throws: LedgerError.beforeOpening) {
                try await store.resolveImport(item, as: .record(.expense, account: bank, category: nil))
            }
            try await store.resolveImport(item, as: .record(.expense, account: bank, category: "餐饮", historical: true))
            let snapshot = try await store.snapshot(on: item.line.date)
            #expect(snapshot.cashFen == 500_000 && snapshot.todayExpenseFen == 500)
        }
    }
}

extension ReconciliationTests {
    @Test func importedCreditRefundStaysOnItsCardAndUndoReopensTheEvidence() async throws {
        try await ledger { store, bank, _ in
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 10, paymentDay: 20, payFromID: bank,
                date: CreditCycle.date("2025-01-01"))
            let file = try document(
                """
                2025-01-02 09:00:00,早安咖啡,支出,16.80,花呗,成功,H01
                2025-01-03 10:00:00,早安咖啡退款,收入,5.00,花呗,退款成功,HR01
                """)
            try await store.commitImport(store.previewImport(file))
            let pending = try await store.snapshot()
            let event = try #require(pending.imports.pending.first)
            let purchase = try #require(pending.entries.first?.id)
            let wrong = try await store.record(
                .init(kind: .expense, amountFen: 1_680, accountID: bank), date: file.lines[0].date)
            await #expect(throws: ImportError.invalidChoice) {
                try await store.resolveImport(event, as: .refund(expense: wrong))
            }
            try await store.reverse(transactionID: wrong)
            try await store.resolveImport(event, as: .refund(expense: purchase))
            let saved = try await store.snapshot(on: file.lines[0].date)
            let refund = try #require(saved.entries.first { $0.kind == .refund })
            #expect(refund.draft.accountID == card && saved.cashFen == 500_000)
            #expect(saved.creditDebtFen == 1_180 && saved.todayExpenseFen == 1_180)
            #expect(try await store.previewImport(file).newCount == 0)
            try await store.reverse(transactionID: refund.id)
            let undo = try await store.snapshot(on: file.lines[0].date)
            #expect(undo.creditDebtFen == 1_680 && undo.todayExpenseFen == 1_680)
            #expect(undo.imports.pending.first?.id == event.id && undo.cashFen == 500_000)
        }
    }

    @Test func twoEqualPartialRefundsWithDifferentReliableIDsAreIndependent() async throws {
        try await ledger { store, _, _ in
            let file = try document(
                """
                \(coffee)
                2025-01-02 10:00:00,早安咖啡退款,收入,5.00,工资卡,退款成功,RA01
                2025-01-02 10:01:00,早安咖啡退款,收入,5.00,工资卡,退款成功,RA02
                """)
            let group = try await store.commitImport(store.previewImport(file))
            let state = try await store.snapshot()
            let id = try #require(state.entries.first?.id)
            try #require(state.imports.pending.count == 2)
            for item in state.imports.pending {
                try await store.resolveImport(item, as: .refund(expense: id))
            }
            let saved = try await store.snapshot(on: file.lines[0].date)
            #expect(saved.cashFen == 499_320 && saved.todayExpenseFen == 680 && saved.imports.pending.isEmpty)
            let plan = try await store.retainedImportEntries(group)
            #expect(plan.isEmpty)
            try await store.undoImport(group, expectedRetained: plan)
            let undone = try await store.snapshot(on: file.lines[0].date)
            #expect(undone.cashFen == 500_000 && undone.todayExpenseFen == 0)
        }
    }

    @Test func unlinkingAnOwnedEntryCannotDebitItAgain() async throws {
        try await ledger { store, bank, _ in
            try await store.commitImport(store.previewImport(document(coffee)))
            let first = try await store.snapshot()
            let entry = try #require(first.entries.first)
            let source = try #require(first.imports.linked[entry.id]?.first)
            try await store.unlinkImport(source)
            let reopened = try #require(try await store.snapshot().imports.pending.first)
            await #expect(throws: ImportError.invalidChoice) {
                try await store.resolveImport(reopened, as: .record(.expense, account: bank, category: "餐饮"))
            }
            let after = try await store.snapshot()
            #expect(after.cashFen == 498_320 && after.entries.count == 1)
        }
    }

    @Test(arguments: [true, false])
    func batchRecognizesItsOriginalEntryEvenAfterRelinking(reattach: Bool) async throws {
        try await ledger { store, _, _ in
            let batch = try await store.commitImport(store.previewImport(document(coffee)))
            let first = try await store.snapshot()
            let id = try #require(first.entries.first?.id)
            let source = try #require(first.imports.linked[id]?.first)
            try await store.unlinkImport(source)
            if reattach {
                let event = try #require(try await store.snapshot().imports.pending.first)
                try await store.resolveImport(event, as: .match(id))
                let relinked = try await store.snapshot()
                #expect(relinked.imports.batches.first?.added == 1)
            }
            let plan = try await store.retainedImportEntries(batch)
            #expect(plan == (reattach ? [] : [id]))
            try await store.undoImport(batch, expectedRetained: plan)
            let after = try await store.snapshot()
            #expect(after.cashFen == (reattach ? 500_000 : 498_320))
            #expect(after.imports.batches.first?.retained == (reattach ? 0 : 1))
            #expect(after.entries.first?.isReversed == reattach)
        }
    }
}

extension ReconciliationTests {
    @Test func detachedActiveOrderStillBlocksASecondVersionUntilReversed() async throws {
        try await ledger { store, bank, _ in
            try await store.commitImport(store.previewImport(document(coffee)))
            let old = try await store.snapshot()
            let entry = try #require(old.entries.first)
            let source = try #require(old.imports.linked[entry.id]?.first)
            try await store.unlinkImport(source)
            let corrected = try document(coffee.replacingOccurrences(of: "16.80", with: "18.00"))
            try await store.commitImport(store.previewImport(corrected))
            let next = try await store.snapshot()
            let revision = try #require(next.imports.pending.first { $0.line.amountFen == 1800 })
            #expect(revision.acceptedVersionFen == 1680)
            let action = ImportResolution.record(.expense, account: bank, category: nil)
            await #expect(throws: ImportError.conflict) { try await store.resolveImport(revision, as: action) }
            try await store.reverse(transactionID: entry.id)
            let current = try #require(try await store.snapshot().imports.pending.first { $0.id == revision.id })
            try await store.resolveImport(current, as: action)
            #expect(try await store.snapshot().cashFen == 498_200)
        }
    }
}
