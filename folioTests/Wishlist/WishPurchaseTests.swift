import Foundation
import Testing

@testable import folio

struct WishPurchaseTests {
    private func withWish(_ run: (LedgerStore, String, Wish, URL) async throws -> Void) async throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + "/ledger.sqlite")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = try await LedgerStore.open(at: file)
        let start = try #require(CreditCycle.date("2025-01-01"))
        let bank = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000, date: start)
        try await store.savePlanning(.init(emergencyFen: 300_000))
        try await store.addWish(.init(name: "耳机", targetFen: 120_000, priority: .high, note: "通勤"))
        let watched = try #require(try await store.snapshot().wishes.first)
        try await store.adjustWish(watched, by: 60_000)
        try await run(store, bank, #require(try await store.snapshot().wishes.first), file)
        try? await store.close()
    }

    @Test func cashTrialMatchesOnePurchaseAndItsReversalRestoresPausedSavings() async throws {
        try await withWish { store, bank, saving, _ in
            try await store.setWish(saving, status: .paused)
            let state = try await store.snapshot()
            let wish = try #require(state.wishes.first)
            let trial = try state.plan.simulate(amountFen: 120_000, applyingWishFen: wish.reservedFen)
            #expect(state.plan.projection?.discretionaryFen == 140_000)
            #expect(trial.projection.projectedCashFen == 380_000 && trial.projection.discretionaryFen == 80_000)
            #expect(throws: PlanningError.invalidAmount) {
                try state.plan.simulate(amountFen: 120_000, applyingWishFen: 60_001)
            }
            let request = UUID()
            await #expect(throws: PlanningError.insufficientBalance) {
                try await store.recordWishPurchase(wish, from: bank, amountFen: 500_001, requestID: request)
            }
            let id = try await store.recordWishPurchase(wish, from: bank, amountFen: 120_000, requestID: request)
            let paid = try await store.snapshot()
            #expect(paid.entries.map(\.id) == [id] && paid.entries.first?.linkedWish?.id == wish.id)
            #expect(paid.todayExpenseFen == 120_000 && paid.cashFen == trial.projection.projectedCashFen)
            #expect(paid.plan.projection?.discretionaryFen == trial.projection.discretionaryFen)
            #expect(paid.wishes.first?.releasedFen == 60_000 && paid.wishes.first?.convertedFen == 0)
            let draft = try #require(paid.entries.first?.draft)
            await #expect(throws: LedgerError.mismatchedRetry) { try await store.record(draft, requestID: request) }
            await #expect(throws: LedgerError.mismatchedRetry) {
                try await store.recordWishPurchase(wish, from: bank, amountFen: 115_000, requestID: request)
            }
            try await store.reverse(transactionID: id)
            #expect(try await store.recordWishPurchase(wish, from: bank, amountFen: 120_000, requestID: request) == id)
            let undone = try await store.snapshot()
            #expect(undone.wishes.first?.status == .paused && undone.plan.wishesFen == 60_000)
            #expect(undone.wishes.first?.changes.map(\.amountFen) == [60_000, -60_000, 60_000])
            #expect(undone.cashFen == state.cashFen && undone.todayExpenseFen == 0)
            #expect(undone.entries.count == 1 && undone.entries.first?.linkedWish == nil)
        }
    }

    @Test func selectingImportedExpenseOnceDoesNotChargeAgainOrSettleAnotherBill() async throws {
        try await withWish { store, bank, wish, _ in
            let csv = """
                交易时间,商户,收支,金额,支付方式,交易状态,流水号
                2025-01-02 09:00:00,耳机店,支出,1199.00,工资卡,成功,A01
                """
            let document = try StatementReader.decode(Data(csv.utf8), format: "csv", preferredSource: .alipay)
            let batch = try await store.commitImport(store.previewImport(document))
            let original = try await store.snapshot()
            let expense = try #require(original.entries.first)
            #expect(original.cashFen == 380_100 && expense.canCompleteWish(priceFen: 119_900))
            await #expect(throws: WishError.invalidPurchase) { try await store.linkWish(wish, to: expense.id) }
            let link = UUID()
            for _ in 0..<2 { try await store.linkWish(wish, to: expense.id, amountFen: 119_900, requestID: link) }
            let paid = try await store.snapshot()
            #expect(paid.entries.map(\.id) == [expense.id] && paid.cashFen == original.cashFen)
            #expect(paid.plan.wishesFen == 0 && paid.plan.projection?.discretionaryFen == 80_100)
            let achieved = try #require(paid.wishes.first)
            #expect(achieved.status == .achieved && achieved.purchaseID == expense.id)
            let otherID = try await store.addWish(.init(name: "另一件", targetFen: 119_900))
            let other = try #require(try await store.snapshot().wishes.first { $0.id == otherID })
            await #expect(throws: WishError.invalidPurchase) { try await store.linkWish(other, to: expense.id) }
            try await store.addBill(name: "租金", amountFen: 119_900, dueOn: BusinessDay.local(Date()), accountID: bank)
            let bill = try #require(try await store.snapshot().plan.bills.first)
            await #expect(throws: WishError.linked) { try await store.linkBill(bill, to: expense.id) }
            try await store.undoImport(batch)
            let retained = try await store.snapshot()
            #expect(retained.entries.first?.linkedWish?.id == wish.id && retained.cashFen == original.cashFen)
            #expect(retained.imports.linked.isEmpty && retained.entries.first?.isReversed == false)
            let unlink = UUID()
            for _ in 0..<2 { try await store.unlinkWish(achieved, requestID: unlink) }
            let reopened = try await store.snapshot()
            #expect(reopened.plan.wishesFen == 60_000 && reopened.entries.first?.linkedWish == nil)
            #expect(reopened.entries.count == 1 && reopened.cashFen == original.cashFen)
            try await store.linkBill(bill, to: expense.id)
            await #expect(throws: WishError.invalidPurchase) { try await store.linkWish(other, to: expense.id) }
        }
    }

    @Test func coolingBlocksBothPostingAndLinkingUntilExplicitlyChanged() async throws {
        try await withWish { store, bank, wish, _ in
            var draft = wish.draft
            draft.coolingUntil = Date().addingTimeInterval(86400)
            try await store.editWish(wish, to: draft)
            let waiting = try #require(try await store.snapshot().wishes.first)
            let past = try #require(CreditCycle.date("2025-01-02"))
            await #expect(throws: WishError.cooling) {
                try await store.recordWishPurchase(waiting, from: bank, amountFen: 120_000, date: past)
            }
            let expense = try await store.record(.init(kind: .expense, amountFen: 120_000, accountID: bank))
            await #expect(throws: WishError.cooling) { try await store.linkWish(waiting, to: expense) }
            #expect(try await store.snapshot().wishes == [waiting])
            draft.coolingUntil = Date().addingTimeInterval(-5)
            try await store.editWish(waiting, to: draft)
            let ready = try #require(try await store.snapshot().wishes.first)
            try await store.linkWish(ready, to: expense)
            #expect(try await store.snapshot().entries.count == 1)
        }
    }

    @Test func cashTrialWarnsAboutBillsAssignedToTheSelectedCard() async throws {
        try await withWish { store, bank, wish, _ in
            let wallet = try await store.addAccount(name: "房租卡", kind: .bank, openingFen: 100_000)
            try await store.addBill(name: "房租", amountFen: 80_000, dueOn: BusinessDay.local(Date()), accountID: wallet)
            let plan = try await store.snapshot().plan
            #expect(plan.gaps.isEmpty)
            let trial = try plan.simulate(amountFen: 60_000, applyingWishFen: wish.reservedFen, cashAccountID: wallet)
            #expect(!trial.insufficientCash && trial.payerGap?.amountFen == 40_000)
            #expect(try plan.simulate(amountFen: 60_000, cashAccountID: bank).payerGap == nil)
            #expect(try plan.simulate(amountFen: 120_000, cashAccountID: wallet).insufficientCash)
            try await store.recordWishPurchase(wish, from: wallet, amountFen: 60_000)
            let paid = try await store.snapshot().plan
            #expect(paid.gaps.first?.amountFen == trial.payerGap?.amountFen)
            #expect(paid.projection?.discretionaryFen == trial.projection.discretionaryFen)
        }
    }

    @Test func detachedCreditImportCanBeUndoneWithoutOrphaningDebtOrReserveHistory() async throws {
        try await withWish { store, bank, wish, _ in
            let start = try #require(CreditCycle.date("2025-01-01"))
            try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 10, paymentDay: 20,
                payFromID: bank, date: start)
            let csv = """
                交易时间,商户,收支,金额,支付方式,交易状态,流水号
                2025-01-02 09:00:00,耳机店,支出,1200.00,花呗,成功,W02
                """
            let document = try StatementReader.decode(Data(csv.utf8), format: "csv", preferredSource: .alipay)
            let batch = try await store.commitImport(store.previewImport(document))
            let expense = try #require(try await store.snapshot().entries.first)
            try await store.linkWish(wish, to: expense.id)
            let achieved = try #require(try await store.snapshot().wishes.first)
            #expect(achieved.convertedFen == 60_000)
            try await store.unlinkWish(achieved)
            #expect(try await store.snapshot().creditDebtFen == 120_000)
            try await store.undoImport(batch)
            let undone = try await store.snapshot()
            #expect(undone.creditDebtFen == 0 && undone.entries.first?.isReversed == true)
            #expect(undone.plan.wishesFen == 60_000 && undone.wishes.first?.changes.count == 3)
            #expect(undone.plan.projection?.discretionaryFen == 140_000)
        }
    }

    @Test func encryptedBackupRestoresOpenAndPurchasedWishesIncludingUndoHistory() async throws {
        try await withWish { store, bank, wish, file in
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 10, paymentDay: 20, payFromID: bank)
            let before = try await store.snapshot()
            let credit = try #require(before.creditAccounts.first)
            let trial = try before.plan.simulate(amountFen: 100_000, credit: credit, applyingWishFen: wish.reservedFen)
            let receipt = try await store.recordWishPurchase(wish, from: card, amountFen: 100_000)
            try await store.addWish(
                .init(
                    name: "旅行", targetFen: 500_000, productURL: "https://example.org",
                    note: "春节", coolingUntil: Date().addingTimeInterval(86400)))
            let original = try await store.snapshot()
            #expect(original.plan.projection?.discretionaryFen == trial.projection.discretionaryFen)
            #expect(original.plan.projection?.projectedCashFen == trial.projection.projectedCashFen)
            let password = UUID().uuidString
            let data = try await LedgerBackup.export(store, password: password)
            let preview = try await LedgerBackup.preview(data, password: password)
            #expect(preview.wishCount == 2 && preview.entryCount == 1)
            try await store.reverse(transactionID: receipt)
            let undone = try await store.snapshot()
            let vault = RecoveryVault(ledgerFile: file)
            try await LedgerBackup.restore(data, password: password, to: store, recovery: vault)
            try await store.close()
            let reopened = try await LedgerStore.open(at: file)
            let restored = try await reopened.snapshot()
            #expect(restored.wishes == original.wishes && restored.creditDebtFen == 100_000)
            #expect(restored.entries.first?.linkedWish?.id == wish.id)
            try await reopened.reverse(transactionID: receipt)
            let correction = try await reopened.snapshot()
            #expect(correction.plan.wishesFen == undone.plan.wishesFen && correction.creditDebtFen == 0)
            #expect(correction.plan.projection?.discretionaryFen == 140_000)
            let recovery = try Data(contentsOf: #require(try vault.copies().first))
            try await LedgerBackup.restore(recovery, password: password, to: reopened, recovery: vault)
            #expect(try await reopened.snapshot().wishes == undone.wishes)
            try await reopened.close()
        }
    }

    @Test func laterWalletAndBankEvidenceAndRefundPreserveOneWishPurchase() async throws {
        try await withWish { store, bank, wish, file in
            func document(_ row: String, source: StatementSource = .alipay) throws -> StatementDocument {
                let csv = "交易时间,商户,收支,金额,支付方式,交易状态,流水号\n" + row
                return try StatementReader.decode(Data(csv.utf8), format: "csv", preferredSource: source)
            }
            let wallet = try document("2025-01-02 09:00:00,耳机店,支出,1200.00,工资卡,成功,SALE-01")
            let day = try #require(wallet.lines.first?.date)
            let id = try await store.recordWishPurchase(
                wish, from: bank, amountFen: 120_000, channel: "支付宝", date: day)
            let review = try await store.previewImport(wallet)
            #expect(review.reviewCount == 1 && review.newCount == 0)
            try await store.commitImport(review)
            let evidence = try #require(try await store.snapshot().imports.pending.first)
            try await store.resolveImport(evidence, as: .match(id))
            let bankFile = try document("2025-01-02 09:00:20,耳机店,支出,1200.00,工资卡,成功,BANK-01", source: .bank)
            let support = try await store.previewImport(bankFile)
            #expect(support.matchedCount == 1 && support.newCount == 0)
            try await store.commitImport(support)
            let linked = try await store.snapshot(on: day)
            #expect(linked.entries.map(\.id) == [id] && linked.imports.linked[id]?.count == 2)
            #expect(linked.todayExpenseFen == 120_000 && linked.cashFen == 380_000)
            let refund = try document("2025-01-03 09:00:00,耳机店退款,收入,200.00,工资卡,退款成功,REFUND-01")
            let batch = try await store.commitImport(store.previewImport(refund))
            let pending = try #require(try await store.snapshot().imports.pending.first)
            try await store.resolveImport(pending, as: .refund(expense: id))
            let returned = try await store.snapshot(on: day)
            #expect(returned.todayExpenseFen == 100_000 && returned.cashFen == 400_000)
            #expect(returned.entries.first { $0.id == id }?.refundedFen == 20_000)
            #expect(returned.wishes.first?.status == .achieved && returned.plan.wishesFen == 0)
            await #expect(throws: LedgerError.dependentRefund) { try await store.reverse(transactionID: id) }
            let password = UUID().uuidString
            let backup = try await LedgerBackup.export(store, password: password)
            try await store.undoImport(batch)
            try await store.reverse(transactionID: id)
            #expect(try await store.snapshot().plan.wishesFen == 60_000)
            try await LedgerBackup.restore(
                backup, password: password, to: store, recovery: RecoveryVault(ledgerFile: file))
            let restored = try await store.snapshot(on: day)
            #expect(restored.imports.linked[id]?.count == 2 && restored.todayExpenseFen == 100_000)
            let bought = try #require(restored.wishes.first)
            try await store.unlinkWish(bought)
            let reopened = try await store.snapshot(on: day)
            #expect(reopened.cashFen == 400_000 && reopened.todayExpenseFen == 100_000)
            #expect(reopened.wishes.first?.reservedFen == 60_000 && reopened.entries.count == 2)
            #expect(try await store.previewImport(wallet).duplicates == 1)
        }
    }
}
