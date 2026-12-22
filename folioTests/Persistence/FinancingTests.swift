import Foundation
import Testing

@testable import folio

struct FinancingTests {
    private func day(_ n: Int) throws -> Date {
        try #require(CreditCycle.date(String(format: "2025-01-%02d", n)))
    }

    @Test func shortMonthsAndRoundingPreserveQuotedTotals() throws {
        let terms = FinancingTerms(principalFen: 10_001, count: 3, firstDueOn: "2025-01-31", interestFen: 31, feeFen: 5)
        let periods = try terms.schedule()
        #expect(periods.compactMap(\.dueOn) == ["2025-01-31", "2025-02-28", "2025-03-31"])
        #expect(periods.map(\.principalFen) == [3_333, 3_333, 3_335])
        #expect(periods.reduce(0) { $0 + $1.remainingFen } == 10_037)
    }

    @Test func payLaterConversionAndRefundReplaceThePreviousDue() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let opening = try await store.snapshot()
            let bank = try #require(opening.accounts.first?.id)
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, limitFen: 20_000, statementDay: 10, paymentDay: 20,
                payFromID: bank, date: day(1))
            let purchase = try await store.record(
                .init(kind: .expense, amountFen: 12_000, accountID: card), date: day(2))
            let draft = FinancingDraft(
                kind: .purchase, name: "家电分期", cashAccountID: bank,
                terms: .init(principalFen: 12_000, count: 3, firstDueOn: "2025-01-20", feeFen: 300), sourceID: purchase)
            let request = UUID()
            let id = try await store.createFinancing(draft, requestID: request, date: day(3))
            let retry = try await store.createFinancing(draft, requestID: request, date: day(3))
            let book = try await store.snapshot(on: day(2))
            #expect(id == retry && book.entries.count == 1 && book.todayExpenseFen == 12_000)
            #expect(book.creditDebtFen == 12_000 && book.creditAccounts.first?.availableFen == 8_000)
            #expect(book.creditAccounts.first?.unbilledFen == 0 && book.creditAccounts.first?.installmentFen == 12_000)
            #expect(book.plan.projection?.discretionaryFen == 495_900 && book.plan.payments.count == 3)
            await #expect(throws: FinancingError.financed) { try await store.reverse(transactionID: purchase) }
            let refund = try await store.refund(expenseID: purchase, amountFen: 2_000, date: day(4))
            let returned = try await store.snapshot(on: day(2))
            #expect(returned.todayExpenseFen == 10_000 && returned.creditDebtFen == 10_000)
            #expect(returned.financingPlans.first?.remainingPrincipalFen == 10_000)
            try await store.reverse(transactionID: refund)
            try await store.cancelFinancing(planID: id)
            let restored = try await store.snapshot(on: day(2))
            #expect(restored.financingPlans.isEmpty && restored.creditAccounts.first?.unbilledFen == 12_000)
            try await store.reverse(transactionID: purchase)
        }
    }

    @Test func refundedInstallmentsStayClosedAfterNewPurchasesAndFeesCanBeWaived() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let initial = try await store.snapshot()
            let bank = try #require(initial.accounts.first?.id)
            let card = try await store.addCreditAccount(
                name: "信用卡", kind: .creditCard, limitFen: 50_000, statementDay: 10, paymentDay: 20,
                payFromID: bank, date: day(1))
            let purchase = try await store.record(
                .init(kind: .expense, amountFen: 10_000, accountID: card), date: day(2))
            let plan = try await store.createFinancing(
                .init(
                    kind: .purchase, name: "家电", cashAccountID: bank,
                    terms: .init(principalFen: 10_000, count: 2, firstDueOn: "2025-01-20", feeFen: 1_000),
                    sourceID: purchase), date: day(3))
            try await store.payFinancing(planID: plan, accountID: bank, amountFen: 5_500, date: day(4))
            try await store.refund(expenseID: purchase, amountFen: 5_000, date: day(5))
            try await store.payFinancing(
                planID: plan, accountID: bank, amountFen: 0, mode: .payoff(interestFen: 0, feeFen: 0), date: day(6))
            try await store.record(.init(kind: .expense, amountFen: 2_000, accountID: card), date: day(7))
            let closed = try await store.snapshot(on: day(6))
            #expect(closed.financingPlans.first?.isPaid == true && closed.creditAccounts.first?.unbilledFen == 2_000)
            #expect(closed.cashFen == 494_500 && closed.entries.count == 4 && closed.todayExpenseFen == 0)
            let waiver = try #require(closed.financingPlans.first?.payments.first)
            #expect(waiver.isWaiver)
            try await store.reverseFinancingPayment(waiver)
            let restored = try await store.snapshot(on: day(6))
            #expect(restored.financingPlans.first?.remainingFen == 500 && restored.cashFen == 494_500)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func cardStatementConvertsOnlyUnpaidPrincipalAndKeepsOriginalSpending() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let opening = try await store.snapshot()
            let bank = try #require(opening.accounts.first?.id)
            let card = try await store.addCreditAccount(
                name: "信用卡", kind: .creditCard, limitFen: 100_000, statementDay: 10, paymentDay: 20,
                payFromID: bank, date: day(1))
            for value: Int64 in [10_000, 5_000] {
                try await store.record(.init(kind: .expense, amountFen: value, accountID: card), date: day(2))
            }
            let bill = try await store.closeStatement(accountID: card, closesOn: day(10), dueOn: day(20))
            try await store.repay(statementID: bill, from: bank, amountFen: 3_000, date: day(11))
            let id = try await store.createFinancing(
                .init(
                    kind: .statement, name: "一月账单", cashAccountID: bank,
                    terms: .init(principalFen: 12_000, count: 3, firstDueOn: "2025-01-20", policy: .fullPrincipal),
                    sourceID: bill), date: day(12))
            let partial = try await store.payFinancing(planID: id, accountID: bank, amountFen: 4_500, date: day(13))
            let book = try await store.snapshot(on: day(13))
            let statement = try #require(book.creditAccounts.first?.statements.first)
            #expect(statement.paidFen == 3_000 && statement.financedFen == 12_000 && statement.remainingFen == 0)
            #expect(book.todayExpenseFen == 0 && book.entries.reduce(0) { $0 + $1.expenseFen } == 15_000)
            #expect(book.creditDebtFen == 7_500 && book.financingPlans.first?.nextPeriod?.principalFen == 3_500)
            #expect(book.plan.projection?.discretionaryFen == 485_000 && book.netFundsFen == 485_000)
            await #expect(throws: FinancingError.hasPayments) { try await store.cancelFinancing(planID: id) }
            try await store.reverse(transactionID: partial)
            try await store.cancelFinancing(planID: id)
            let restored = try await store.snapshot(on: day(13))
            #expect(restored.creditAccounts.first?.billedFen == 12_000 && restored.cashFen == 497_000)
        }
    }

    @Test func convertedWishReserveFollowsTheDebtOnceAndSurvivesUndo() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let initial = try await store.snapshot()
            let bank = try #require(initial.accounts.first?.id)
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 10, paymentDay: 20, payFromID: bank, date: day(1))
            try await store.savePlanning(.init(cadence: .monthly(15), reserveFutureCredit: false))
            try await store.addWish(.init(name: "耳机", targetFen: 12_000))
            let wish = try #require(try await store.snapshot().wishes.first)
            try await store.adjustWish(wish, by: 6_000)
            let funded = try #require(try await store.snapshot().wishes.first)
            let expense = try await store.recordWishPurchase(funded, from: card, amountFen: 12_000, date: day(2))
            let id = try await store.createFinancing(
                .init(
                    kind: .purchase, name: "耳机分期", cashAccountID: bank,
                    terms: .init(principalFen: 12_000, count: 3, firstDueOn: "2025-01-20"), sourceID: expense),
                date: day(3))
            let payment = try await store.payFinancing(planID: id, accountID: bank, amountFen: 4_000, date: day(4))
            let paid = try await store.snapshot(on: day(4))
            #expect(
                paid.plan.projection?.extraDebtReserveFen == 2_000 && paid.plan.projection?.discretionaryFen == 494_000)
            try await store.reverse(transactionID: payment)
            try await store.cancelFinancing(planID: id)
            let undone = try await store.snapshot(on: day(4))
            #expect(
                undone.plan.projection?.extraDebtReserveFen == 6_000
                    && undone.plan.projection?.discretionaryFen == 494_000)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func loanPartialPrincipalAndPayoffUseActualChargesAndUndo() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let opening = try await store.snapshot()
            let bank = try #require(opening.accounts.first?.id)
            let id = try await store.createFinancing(
                .init(
                    kind: .consumer, name: "消费贷", cashAccountID: bank,
                    terms: .init(
                        principalFen: 30_000, count: 3, firstDueOn: "2025-01-20", interestFen: 600, feeFen: 90,
                        policy: .nextPeriods(2))), date: day(2))
            let borrowed = try await store.snapshot(on: day(2))
            #expect(borrowed.cashFen == 530_000 && borrowed.loanDebtFen == 30_000 && borrowed.netFundsFen == 500_000)
            #expect(borrowed.entries.first?.incomeFen == 0 && borrowed.plan.projection?.discretionaryFen == 509_540)
            let part = try await store.payFinancing(planID: id, accountID: bank, amountFen: 1_230, date: day(3))
            let early = try await store.payFinancing(
                planID: id, accountID: bank, amountFen: 5_000, mode: .principalOnly, date: day(4))
            let reduced = try await store.snapshot(on: day(3))
            #expect(reduced.todayExpenseFen == 230 && reduced.loanDebtFen == 24_000)
            #expect(reduced.plan.projection?.discretionaryFen == 509_540)
            await #expect(throws: FinancingError.latestFirst) { try await store.reverse(transactionID: part) }
            let request = UUID()
            let payoff = try await store.payFinancing(
                planID: id, accountID: bank, amountFen: 24_150, mode: .payoff(interestFen: 50, feeFen: 100),
                requestID: request, date: day(5))
            let retry = try await store.payFinancing(
                planID: id, accountID: bank, amountFen: 24_150, mode: .payoff(interestFen: 50, feeFen: 100),
                requestID: request, date: day(5))
            let closed = try await store.snapshot(on: day(5))
            #expect(retry == payoff && closed.todayExpenseFen == 150 && closed.entries.count == 4)
            #expect(closed.loanDebtFen == 0 && closed.financingPlans.first?.isPaid == true)
            #expect(closed.cashFen == 499_620 && closed.plan.projection?.discretionaryFen == 499_620)
            try await store.reverse(transactionID: payoff)
            let restored = try await store.snapshot(on: day(5))
            #expect(restored.financingPlans == reduced.financingPlans && restored.todayExpenseFen == 0)
            try await store.reverse(transactionID: early)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func personalLoansProtectUndatedDebtAndOnlyRecognizeCollectedInterest() async throws {
        try await AgentTestLedger.withLedger { store, url in
            let opening = try await store.snapshot()
            let bank = try #require(opening.accounts.first?.id)
            let payable = try await store.createFinancing(
                .init(
                    kind: .borrow, name: "甲", cashAccountID: bank,
                    terms: .init(principalFen: 20_000, count: 1, firstDueOn: nil)), date: day(2))
            let claim = try await store.createFinancing(
                .init(
                    kind: .lend, name: "乙", cashAccountID: bank,
                    terms: .init(principalFen: 30_000, count: 2, firstDueOn: "2025-01-15", interestFen: 200)),
                date: day(3))
            let lent = try await store.snapshot(on: day(3))
            #expect(lent.netFundsFen == 500_000 && lent.cashFen == 490_000 && lent.receivableFen == 30_000)
            #expect(lent.plan.projection?.discretionaryFen == 470_000 && lent.plan.payments.isEmpty)
            try await store.payFinancing(planID: payable, accountID: bank, amountFen: 8_000, date: day(4))
            let collected = try await store.payFinancing(
                planID: claim, accountID: bank, amountFen: 18_200, date: day(5))
            let book = try await store.snapshot(on: day(5))
            #expect(book.entries.count == 4 && book.entries.first?.amountFen == 18_200)
            #expect(book.entries.first?.incomeFen == 200 && book.receivableFen == 12_000 && book.loanDebtFen == 12_000)
            #expect(book.plan.projection?.discretionaryFen == 488_200 && book.netFundsFen == 500_200)
            #expect(try QuestionPlan.answer(.init(intent: .debt), in: book).amountFen == 12_000)
            let claims = try QuestionPlan.answer(
                .init(intent: .debt, filter: .init(accountKind: .receivable)), in: book)
            #expect(claims.amountFen == 12_000)
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
            try await store.reverse(transactionID: collected)
            try await store.cancelFinancing(planID: claim)
            let restored = try await store.snapshot(on: day(5))
            #expect(restored.receivableFen == 0 && restored.cashFen == 512_000 && restored.netFundsFen == 500_000)
        }
    }
}
