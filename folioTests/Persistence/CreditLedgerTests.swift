import Foundation
import Testing

@testable import folio

struct CreditLedgerTests {
    private func withLedger(_ body: (LedgerStore, URL) async throws -> Void) async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.sqlite")
        let store = try await LedgerStore.open(at: url)
        try await body(store, url)
    }

    private func day(_ number: Int) throws -> Date {
        let calendar = Calendar(identifier: .gregorian)
        return try #require(calendar.date(from: DateComponents(year: 2025, month: 1, day: number, hour: 12)))
    }

    @Test(arguments: [AccountKind.creditCard, .payLater])
    func creditReturnsFollowThePurchaseThroughBillingAndRepayment(_ kind: AccountKind) async throws {
        try await withLedger { store, url in
            let bank = try await store.addAccount(name: "还款卡", kind: .bank, openingFen: 50_000, date: day(1))
            let card = try await store.addCreditAccount(
                name: "信用支付", kind: kind, limitFen: 10_000, statementDay: 10, paymentDay: 20,
                payFromID: bank, date: day(1))
            let purchase = try await store.record(
                .init(kind: .expense, amountFen: 10_000, accountID: card), date: day(8))
            let request = UUID()
            let early = try await store.refund(expenseID: purchase, amountFen: 2_000, requestID: request, date: day(9))
            let replay = try await store.refund(expenseID: purchase, amountFen: 2_000, requestID: request, date: day(9))
            #expect(early == replay)
            let unbilled = try await store.snapshot(on: day(8))
            #expect(unbilled.creditAccounts.first?.unbilledFen == 8_000 && unbilled.todayExpenseFen == 8_000)
            #expect(unbilled.cashFen == 50_000 && unbilled.plan.projection?.discretionaryFen == 42_000)
            let bill = try await store.closeStatement(
                accountID: card, closesOn: day(10), dueOn: day(20), reportedFen: 8_000)
            let later = try await store.refund(expenseID: purchase, amountFen: 3_000, date: day(11))
            let billed = try await store.snapshot(on: day(8))
            let due = try #require(billed.creditAccounts.first?.statements.first)
            #expect(due.amountFen == 8_000 && due.paidFen == 0 && due.remainingFen == 5_000)
            #expect(billed.creditDebtFen == 5_000 && billed.plan.projection?.discretionaryFen == 45_000)
            await #expect(throws: CreditError.invalidRepayment) {
                try await store.repay(statementID: bill, from: bank, amountFen: 5_001, date: day(12))
            }
            try await store.repay(statementID: bill, from: bank, amountFen: 5_000, date: day(12))
            let final = try await store.refund(expenseID: purchase, amountFen: 5_000, date: day(13))
            await #expect(throws: CreditError.invalidRefund) {
                try await store.refund(expenseID: purchase, amountFen: 1, date: day(14))
            }
            let returned = try await store.snapshot(on: day(8))
            #expect(returned.creditDebtFen == 0 && returned.cardCreditFen == 5_000)
            #expect(returned.netFundsFen == 50_000 && returned.cashFen == 45_000 && returned.todayExpenseFen == 0)
            #expect(returned.creditAccounts.first?.statements.first?.paidFen == 5_000)
            #expect(returned.plan.projection?.discretionaryFen == 45_000 && returned.nextCreditPayment == nil)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
            try await store.close()
            let reopened = try await LedgerStore.open(at: url)
            let upcoming = try await reopened.snapshot(on: day(27))
            let trial = try upcoming.plan.simulate(amountFen: 6_000, credit: upcoming.creditAccounts.first)
            let forecast = try CashForecast(plan: upcoming.plan, trial: trial)
            #expect(forecast.days.last?.dueFen == 1_000 && forecast.finalCashFen == 44_000)
            try await reopened.record(.init(kind: .expense, amountFen: 6_000, accountID: card), date: day(14))
            let used = try await reopened.snapshot(on: day(14))
            #expect(used.creditDebtFen == 1_000 && used.cardCreditFen == 0 && used.todayExpenseFen == 6_000)
            #expect(used.plan.projection?.discretionaryFen == 44_000 && trial.projection.discretionaryFen == 44_000)
            try await reopened.reverse(transactionID: final)
            try await reopened.reverse(transactionID: early)
            let restored = try await reopened.snapshot(on: day(8))
            #expect(restored.todayExpenseFen == 7_000 && restored.creditDebtFen == 8_000)
            #expect(restored.netFundsFen == 37_000 && restored.plan.projection?.discretionaryFen == 37_000)
            try await reopened.reverse(transactionID: later)
            let original = try await reopened.snapshot(on: day(8))
            #expect(original.todayExpenseFen == 10_000 && original.creditDebtFen == 11_000)
            #expect(original.creditAccounts.first?.statements.first?.remainingFen == 5_000)
            #expect(original.cashFen == 45_000 && original.netFundsFen == 34_000)
            try await reopened.close()
        }
    }

    @Test func aLaterRefundDoesNotEraseAnEarlierBillOrPayment() async throws {
        try await withLedger { store, _ in
            let bank = try await store.addAccount(name: "银行卡", kind: .bank, openingFen: 50_000, date: day(1))
            let card = try await store.addCreditAccount(
                name: "信用卡", kind: .creditCard, statementDay: 10, paymentDay: 20, date: day(1))
            let expense = try await store.record(
                .init(kind: .expense, amountFen: 10_000, accountID: card), date: day(8))
            let beforeClose = try await store.refund(expenseID: expense, amountFen: 10_000, date: day(9))
            let noBill = try await store.snapshot(on: day(9))
            #expect(noBill.creditAccounts.first?.suggestedClosingDay == nil && noBill.nextCreditPayment == nil)
            try await store.reverse(transactionID: beforeClose)
            let refund = try await store.refund(expenseID: expense, amountFen: 10_000, date: day(14))
            let missingBill = try await store.snapshot(on: day(14))
            #expect(missingBill.creditAccounts.first?.suggestedClosingDay == "2025-01-10")
            let bill = try await store.closeStatement(
                accountID: card, closesOn: day(10), dueOn: day(20), reportedFen: 10_000)
            await #expect(throws: CreditError.invalidRepayment) {
                try await store.repay(statementID: bill, from: bank, amountFen: 1, date: day(15))
            }
            let payment = try await store.repay(statementID: bill, from: bank, amountFen: 6_000, date: day(12))
            await #expect(throws: CreditError.invalidRepayment) {
                try await store.repay(statementID: bill, from: bank, amountFen: 4_001, date: day(11))
            }
            let settled = try await store.snapshot(on: day(8))
            #expect(settled.cashFen == 44_000 && settled.creditDebtFen == 0 && settled.cardCreditFen == 6_000)
            #expect(settled.netFundsFen == 50_000 && settled.plan.projection?.discretionaryFen == 44_000)
            try await store.reverse(transactionID: refund)
            let open = try await store.snapshot(on: day(8))
            #expect(open.creditDebtFen == 4_000 && open.cardCreditFen == 0 && open.todayExpenseFen == 10_000)
            try await store.reverse(transactionID: payment)
            let undo = try await store.snapshot(on: day(8))
            #expect(undo.cashFen == 50_000 && undo.creditDebtFen == 10_000 && undo.netFundsFen == 40_000)
            try await store.close()
        }
    }

    @Test(arguments: [AccountKind.creditCard, .payLater])
    func billingAndRepaymentDoNotCountPurchasesTwice(_ kind: AccountKind) async throws {
        try await withLedger { store, url in
            let purchaseDay = try day(8)
            let closing = try day(10)
            let due = try day(20)
            let bank = try await store.addAccount(name: "银行卡", kind: .bank, openingFen: 50_000, date: day(1))
            let card = try await store.addCreditAccount(
                name: "信用支付", kind: kind, limitFen: 80_000, statementDay: 10, paymentDay: 20,
                payFromID: bank, date: day(1))
            let first = try await store.record(
                .init(kind: .expense, amountFen: 3_200, accountID: card), date: purchaseDay)
            try await store.record(.init(kind: .expense, amountFen: 6_800, accountID: card), date: purchaseDay)
            let pending = try await store.snapshot(on: purchaseDay)
            #expect(pending.cashFen == 50_000)
            #expect(pending.netFundsFen == 40_000)
            #expect(pending.nextCreditPayment?.estimated == true)
            #expect(pending.nextCreditPayment?.amountFen == 10_000)
            #expect(pending.todayExpenseFen == 10_000)
            #expect(pending.creditAccounts.first?.unbilledFen == 10_000)
            #expect(pending.creditAccounts.first?.availableFen == 70_000)

            let issueID = UUID()
            let bill = try await store.closeStatement(
                accountID: card, closesOn: closing, dueOn: due, reportedFen: 10_000, requestID: issueID)
            let issuedAgain = try await store.closeStatement(
                accountID: card, closesOn: closing, dueOn: due, reportedFen: 10_000, requestID: issueID)
            #expect(issuedAgain == bill)
            let issued = try await store.snapshot(on: purchaseDay)
            let credit = try #require(issued.creditAccounts.first)
            #expect(issued.cashFen == 50_000)
            #expect(issued.netFundsFen == pending.netFundsFen)
            #expect(issued.nextCreditPayment?.statementID == bill)
            #expect(issued.todayExpenseFen == 10_000)
            #expect(credit.outstandingFen == 10_000)
            #expect(credit.unbilledFen == 0)
            #expect(credit.billedFen == 10_000)
            #expect(credit.statements.map(\.id) == [bill])
            #expect(credit.statements.first?.amountFen == 10_000)
            #expect(credit.statements.first?.closesOn == "2025-01-10")
            #expect(credit.statements.first?.dueOn == "2025-01-20")
            await #expect(throws: (any Error).self) {
                try await store.reverse(transactionID: first)
            }

            // ¥70 exceeds either purchase alone, so this payment must span both lines.
            let paymentID = UUID()
            let partial = try await store.repay(statementID: bill, from: bank, amountFen: 7_000, requestID: paymentID)
            try await store.close()
            let reopened = try await LedgerStore.open(at: url)
            let retry = try await reopened.repay(statementID: bill, from: bank, amountFen: 7_000, requestID: paymentID)
            #expect(retry == partial)
            let saved = try await reopened.snapshot()
            #expect(saved.cashFen == 43_000)
            #expect(saved.netFundsFen == pending.netFundsFen)
            #expect(saved.nextCreditPayment?.amountFen == 3_000)
            #expect(saved.todayExpenseFen == 0)
            #expect(saved.creditAccounts.first?.statements.first?.remainingFen == 3_000)
            #expect(saved.creditAccounts.first?.availableFen == 77_000)
            #expect(saved.entries.filter { $0.kind == .repayment }.map(\.amountFen) == [7_000])
            try await reopened.repay(statementID: bill, from: bank, amountFen: 3_000)
            let paid = try await reopened.snapshot(on: purchaseDay)
            #expect(paid.cashFen == 40_000)
            #expect(paid.netFundsFen == pending.netFundsFen)
            #expect(paid.nextCreditPayment == nil)
            #expect(paid.todayExpenseFen == 10_000)
            #expect(paid.creditAccounts.first?.outstandingFen == 0)
            #expect(paid.creditAccounts.first?.billedFen == 0)
            #expect(paid.creditAccounts.first?.availableFen == 80_000)
            try await reopened.reverse(transactionID: partial)
            let restored = try await reopened.snapshot(on: purchaseDay)
            #expect(restored.cashFen == 47_000)
            #expect(restored.todayExpenseFen == 10_000)
            #expect(restored.creditAccounts.first?.outstandingFen == 7_000)
            #expect(restored.creditAccounts.first?.statements.first?.remainingFen == 7_000)
            #expect(restored.entries.first { $0.id == partial }?.isReversed == true)
            try await reopened.close()
        }
    }

    @Test func openingDebtIsNotSpendingAndLaterPurchasesRemainUnbilled() async throws {
        try await withLedger { store, _ in
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 10, paymentDay: 20, openingDebtFen: 8_000, date: day(1))
            let opening = try await store.snapshot(on: day(1))
            #expect(opening.cashFen == nil)
            #expect(opening.netFundsFen == nil)
            #expect(opening.todayExpenseFen == 0)
            #expect(opening.creditAccounts.first?.outstandingFen == 8_000)
            #expect(opening.creditAccounts.first?.availableFen == nil)
            let later = try await store.record(.init(kind: .expense, amountFen: 500, accountID: card), date: day(12))
            try await store.closeStatement(accountID: card, closesOn: day(10), dueOn: day(20), reportedFen: 8_000)
            let split = try await store.snapshot(on: day(12))
            #expect(split.todayExpenseFen == 500)
            #expect(split.creditAccounts.first?.billedFen == 8_000)
            #expect(split.nextCreditPayment?.estimated == false)
            #expect(split.nextCreditPayment?.amountFen == 8_000)
            #expect(split.creditAccounts.first?.unbilledFen == 500)
            try await store.reverse(transactionID: later)
            let corrected = try await store.snapshot(on: day(12))
            #expect(corrected.todayExpenseFen == 0)
            #expect(corrected.creditAccounts.first?.outstandingFen == 8_000)
            #expect(corrected.creditAccounts.first?.unbilledFen == 0)
            #expect(corrected.creditAccounts.first?.statements.first?.remainingFen == 8_000)
            try await store.close()
        }
    }

    @Test func invalidBillsAndPaymentsLeaveCashAndDebtUnchanged() async throws {
        try await withLedger { store, _ in
            let bank = try await store.addAccount(name: "银行", kind: .bank, openingFen: 20_000, date: day(1))
            let card = try await store.addCreditAccount(
                name: "信用卡", kind: .creditCard, statementDay: 10, paymentDay: 20, date: day(1))
            try await store.record(.init(kind: .expense, amountFen: 5_000, accountID: card), date: day(7))
            await #expect(throws: (any Error).self) {
                try await store.closeStatement(accountID: card, closesOn: day(10), dueOn: day(20), reportedFen: 4_999)
            }
            let unmatched = try await store.snapshot()
            #expect(unmatched.creditAccounts.first?.statements.isEmpty == true)
            #expect(unmatched.creditAccounts.first?.unbilledFen == 5_000)
            let bill = try await store.closeStatement(accountID: card, closesOn: day(10), dueOn: day(20))
            await #expect(throws: (any Error).self) {
                try await store.closeStatement(accountID: card, closesOn: day(10), dueOn: day(20))
            }
            for (source, amount) in [(bank, 0), (bank, 5_001), (card, 100)] {
                await #expect(throws: (any Error).self) {
                    try await store.repay(statementID: bill, from: source, amountFen: Int64(amount))
                }
            }
            let request = UUID()
            try await store.repay(statementID: bill, from: bank, amountFen: 1_000, requestID: request)
            await #expect(throws: (any Error).self) {
                try await store.repay(statementID: bill, from: bank, amountFen: 500, requestID: request)
            }
            await #expect(throws: (any Error).self) {
                try await store.repay(statementID: bill, from: bank, amountFen: 4_001)
            }
            let result = try await store.snapshot()
            #expect(result.cashFen == 19_000)
            #expect(result.creditAccounts.first?.outstandingFen == 4_000)
            #expect(result.creditAccounts.first?.statements.map(\.remainingFen) == [4_000])
            #expect(result.entries.filter { $0.kind == .repayment }.map(\.amountFen) == [1_000])
            try await store.close()
        }
    }

    @Test func statementSelectionRollsForwardAndCanBeUndoneBeforePayment() async throws {
        try await withLedger { store, _ in
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 10, paymentDay: 20, date: day(1))
            let one = try await store.record(.init(kind: .expense, amountFen: 400, accountID: card), date: day(8))
            let two = try await store.record(.init(kind: .expense, amountFen: 600, accountID: card), date: day(9))
            let key = UUID()
            await #expect(throws: CreditError.staleSelection) {
                try await store.closeStatement(
                    accountID: card, closesOn: day(8), dueOn: day(20),
                    includedIDs: [one, two], requestID: key)
            }
            let bill = try await store.closeStatement(
                accountID: card, closesOn: day(10), dueOn: day(21),
                reportedFen: 400, includedIDs: [one], requestID: key)
            let snapshot = try await store.snapshot()
            let profile = try #require(snapshot.creditAccounts.first)
            #expect(profile.billedFen == 400 && profile.unbilledFen == 600)
            #expect(profile.suggestedClosingDay == "2025-02-10")
            #expect(profile.statements.first?.items.map(\.id) == [one])
            #expect(profile.nextUnpaid?.isOverdue(on: "2025-01-22") == true)
            #expect(profile.nextUnpaid?.isOverdue(on: "2025-01-21") == false)
            await #expect(throws: LedgerError.self) {
                try await store.closeStatement(
                    accountID: card, closesOn: day(10), dueOn: day(21),
                    includedIDs: [two], requestID: key)
            }
            let withdrawID = UUID()
            for _ in 0..<2 { try await store.withdrawStatement(statementID: bill, requestID: withdrawID) }
            let undone = try await store.snapshot()
            #expect(undone.creditAccounts.first?.unbilledFen == 1000)
            #expect(undone.creditAccounts.first?.suggestedClosingDay == "2025-01-10")
            #expect(undone.creditAccounts.first?.statements.isEmpty == true)
            try await store.reverse(transactionID: one)
            try await store.closeStatement(accountID: card, closesOn: day(10), dueOn: day(20), reportedFen: 600)
            let reissued = try await store.snapshot()
            #expect(reissued.creditAccounts.first?.billedFen == 600)
            #expect(reissued.entries.filter { !$0.isReversed }.map(\.id) == [two])
            try await store.close()
        }
    }

    @Test func repaymentIsAtomicAndNeverCrossesStatements() async throws {
        try await withLedger { store, _ in
            let card = try await store.addCreditAccount(
                name: "信用卡", kind: .creditCard, limitFen: 1500,
                statementDay: 10, paymentDay: 20, date: day(1))
            let bank = try await store.addAccount(name: "银行", kind: .bank, openingFen: 800, date: day(1))
            let first = try await store.record(.init(kind: .expense, amountFen: 1000, accountID: card), date: day(5))
            let bill = try await store.closeStatement(accountID: card, closesOn: day(10), dueOn: day(20))
            await #expect(throws: CreditError.insufficientFunds) {
                try await store.repay(statementID: bill, from: bank, amountFen: 900)
            }
            await #expect(throws: CreditError.invalidStatementDates) {
                try await store.repay(statementID: bill, from: bank, amountFen: 100, date: day(9))
            }
            await #expect(throws: CreditError.invalidRepayment) {
                try await store.record(.init(kind: .repayment, amountFen: 800, accountID: bank, destinationID: card))
            }
            let receipt = try await store.repay(statementID: bill, from: bank, amountFen: 800, date: day(11))
            try await store.reverse(transactionID: receipt)
            await #expect(throws: CreditError.statementInUse) { try await store.withdrawStatement(statementID: bill) }
            try await store.repay(statementID: bill, from: bank, amountFen: 800, date: day(11))
            try await store.record(.init(kind: .expense, amountFen: 700, accountID: card), date: day(12))
            let second = try await store.closeStatement(accountID: card, closesOn: day(13), dueOn: day(25))
            let after = try await store.snapshot()
            let credit = try #require(after.creditAccounts.first)
            #expect(credit.statements.map(\.remainingFen) == [700, 200])
            #expect(credit.nextUnpaid?.id == bill)
            #expect(credit.statements.first?.id == second)
            #expect(after.entries.first { $0.id == first }?.statementID == bill)
            #expect(after.cashFen == 0)
            try await store.close()
        }
    }

    @Test func concurrentPaymentRetriesUseOneCashPosting() async throws {
        try await withLedger { store, _ in
            let card = try await store.addCreditAccount(
                name: "信用卡", kind: .creditCard,
                statementDay: 10, paymentDay: 20, openingDebtFen: 1000, date: day(1))
            let bank = try await store.addAccount(name: "银行", kind: .bank, openingFen: 2000, date: day(1))
            let bill = try await store.closeStatement(accountID: card, closesOn: day(10), dueOn: day(20))
            let request = UUID()
            try await withThrowingTaskGroup(of: String.self) { group in
                for _ in 0..<8 {
                    group.addTask {
                        try await store.repay(statementID: bill, from: bank, amountFen: 1000, requestID: request)
                    }
                }
                for try await id in group { #expect(id == request.uuidString) }
            }
            let after = try await store.snapshot()
            #expect(after.cashFen == 1000)
            #expect(after.creditAccounts.first?.outstandingFen == 0)
            #expect(after.entries.count == 1)
            try await store.close()
        }
    }

    @Test func updatingCreditTermsPreservesIssuedDatesAndExistingLines() async throws {
        try await withLedger { store, url in
            let bank = try await store.addAccount(name: "银行卡", kind: .bank, openingFen: 2000, date: day(1))
            let card = try await store.addCreditAccount(
                name: "旧卡", kind: .creditCard, limitFen: 1000,
                statementDay: 10, paymentDay: 20, openingDebtFen: 600, date: day(1))
            try await store.closeStatement(accountID: card, closesOn: day(10), dueOn: day(21))
            try await store.record(.init(kind: .expense, amountFen: 400, accountID: card), date: day(11))
            let bad = CreditTerms(limitFen: 999, statementDay: 12, paymentDay: 25, payFromID: bank)
            await #expect(throws: CreditError.invalidLimit) {
                try await store.updateAccount(accountID: card, name: "新卡", credit: bad)
            }
            let original = try await store.snapshot()
            #expect(original.creditAccounts.first?.name == "旧卡")
            let terms = CreditTerms(limitFen: 2000, statementDay: 15, paymentDay: 25, payFromID: bank)
            let edit = UUID()
            for _ in 0..<2 {
                try await store.updateAccount(accountID: card, name: "新卡", credit: terms, requestID: edit)
            }
            await #expect(throws: LedgerError.self) {
                try await store.updateAccount(accountID: card, name: "其他", credit: terms, requestID: edit)
            }
            try await store.updateAccount(accountID: bank, name: "工资卡")
            try await store.close()
            let next = try await LedgerStore.open(at: url)
            let snapshot = try await next.snapshot()
            let updated = try #require(snapshot.creditAccounts.first)
            #expect(updated.terms == terms && updated.name == "新卡")
            #expect(updated.statements.first?.dueOn == "2025-01-21")
            #expect(updated.suggestedClosingDay == "2025-01-15")
            #expect(updated.billedFen == 600 && updated.unbilledFen == 400)
            #expect(snapshot.accounts.first?.name == "工资卡" && snapshot.cashFen == 2000)
            #expect(snapshot.entries.first?.accountName == "新卡")
            try await next.close()
        }
    }

    @Test func undoAfterUsingRestoredCreditReportsOverLimitWithoutInventingFunds() async throws {
        try await withLedger { store, _ in
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, limitFen: 1000,
                statementDay: 10, paymentDay: 20, openingDebtFen: 1000, date: day(1))
            let bank = try await store.addAccount(name: "银行", kind: .bank, openingFen: 1000, date: day(1))
            let bill = try await store.closeStatement(accountID: card, closesOn: day(10), dueOn: day(20))
            let payment = try await store.repay(statementID: bill, from: bank, amountFen: 800, date: day(12))
            try await store.record(.init(kind: .expense, amountFen: 700, accountID: card), date: day(14))
            try await store.reverse(transactionID: payment)
            let after = try await store.snapshot()
            #expect(after.cashFen == 1000)
            #expect(after.creditAccounts.first?.overLimitFen == 700)
            #expect(after.creditAccounts.first?.availableFen == 0)
            #expect(after.creditAccounts.first?.outstandingFen == 1700)
            try await store.close()
        }
    }

    @Test func sameDayBillsAndPaymentsStayWithTheirOwnCards() async throws {
        try await withLedger { store, url in
            let first = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 10_000, date: day(1))
            let second = try await store.addAccount(name: "储蓄卡", kind: .bank, openingFen: 20_000, date: day(1))
            let huabei = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 10, paymentDay: 20, payFromID: first, date: day(1))
            let card = try await store.addCreditAccount(
                name: "信用卡", kind: .creditCard, statementDay: 10, paymentDay: 20, payFromID: second, date: day(1))
            let one = try await store.record(
                .init(kind: .expense, amountFen: 1680, accountID: huabei, channel: "支付宝"), date: day(8))
            let two = try await store.record(
                .init(kind: .expense, amountFen: 1680, accountID: card, channel: "云闪付"), date: day(8))
            await #expect(throws: CreditError.staleSelection) {
                try await store.closeStatement(
                    accountID: huabei, closesOn: day(10), dueOn: day(20), includedIDs: [two])
            }
            let h = try await store.closeStatement(
                accountID: huabei, closesOn: day(10), dueOn: day(20), includedIDs: [one])
            let c = try await store.closeStatement(
                accountID: card, closesOn: day(10), dueOn: day(20), includedIDs: [two])
            let request = UUID()
            let payment = try await store.repay(
                statementID: h, from: first, amountFen: 1680, requestID: request, date: day(11))
            await #expect(throws: LedgerError.mismatchedRetry) {
                try await store.repay(statementID: c, from: first, amountFen: 1680, requestID: request, date: day(11))
            }
            try await store.repay(statementID: c, from: second, amountFen: 680, date: day(11))
            let result = try await store.snapshot(on: day(8))
            #expect(result.creditDebtFen == 1000 && result.todayExpenseFen == 3360)
            #expect(result.creditAccounts.map(\.billedFen) == [0, 1000])
            #expect(result.accounts.map(\.balanceFen) == [8320, 19320])
            #expect(result.cashFen == 27_640)
            try await store.reverse(transactionID: payment)
            try await store.close()
            let next = try await LedgerStore.open(at: url)
            let restored = try await next.snapshot(on: day(8))
            #expect(restored.creditAccounts.map(\.billedFen) == [1680, 1000])
            #expect(restored.accounts.map(\.balanceFen) == [10_000, 19_320])
            #expect(restored.creditDebtFen == 2680 && restored.cashFen == 29_320)
            #expect(restored.todayExpenseFen == 3360)
            try await next.close()
        }
    }
}
