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

    @Test func payingAndReversingKnownBillsKeepsTheForecastStableAcrossLaunches() async throws {
        try await withLedger { store, url in
            let start = try day(1)
            let opening = try day(1, month: 12, year: 2024)
            let bank = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000, date: opening)
            let huabei = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 26, paymentDay: 8, payFromID: bank,
                openingDebtFen: 120_000, date: opening)
            let card = try await store.addCreditAccount(
                name: "信用卡", kind: .creditCard, statementDay: 28, paymentDay: 20, payFromID: bank,
                openingDebtFen: 80_000, date: opening)
            let statement = try await store.closeStatement(
                accountID: huabei, closesOn: day(26, month: 12, year: 2024), dueOn: day(8))
            try await store.closeStatement(accountID: card, closesOn: day(28, month: 12, year: 2024), dueOn: day(20))
            try await store.savePlanning(.init(cadence: .monthly(26), emergencyFen: 30_000, dailyFloorFen: 6_000))
            let rentID = try await store.addBill(name: "房租", amountFen: 70_000, dueOn: "2025-01-01", accountID: bank)
            let before = try await store.snapshot(on: start)
            let rent = try #require(before.plan.bills.first { $0.id == rentID })
            #expect(before.plan.window.days == 25)
            #expect(before.plan.window.endExclusive == "2025-01-26")
            #expect(before.plan.fixedPaymentsFen == 70_000)
            #expect(before.plan.projection?.dueFen == 200_000)
            #expect(before.plan.projection?.projectedCashFen == 230_000)
            #expect(before.plan.projection?.discretionaryFen == 200_000)
            #expect(before.plan.projection?.availableToAllocateFen == 50_000)
            #expect(before.plan.dailyFen == 8_000)

            let repayment = try await store.repay(statementID: statement, from: bank, amountFen: 120_000, date: start)
            let request = UUID()
            let expense = try await store.payBill(rent, from: bank, requestID: request, date: start)
            try await store.close()
            let reopened = try await LedgerStore.open(at: url)
            let retried = try await reopened.payBill(rent, from: bank, requestID: request, date: start)
            #expect(retried == expense)
            let paid = try await reopened.snapshot(on: start)
            #expect(paid.cashFen == 310_000)
            #expect(paid.todayExpenseFen == 70_000)
            #expect(paid.plan.fixedPaymentsFen == 0)
            #expect(paid.plan.bills.isEmpty)
            #expect(paid.plan.projection?.dueFen == 80_000)
            #expect(paid.plan.projection?.projectedCashFen == 230_000)
            #expect(paid.plan.projection?.discretionaryFen == 200_000)
            try await reopened.reverse(transactionID: expense)
            try await reopened.reverse(transactionID: repayment)
            let restored = try await reopened.snapshot(on: start)
            #expect(restored.cashFen == 500_000)
            #expect(restored.todayExpenseFen == 0)
            #expect(restored.plan.bills.map(\.id) == [rentID])
            #expect(restored.plan.projection?.dueFen == 200_000)
            #expect(restored.plan.projection?.discretionaryFen == 200_000)
            try await reopened.close()
        }
    }

    @Test func protectingUnbilledCreditChangesOnlyDiscretionaryCashUntilDue() async throws {
        try await withLedger { store, _ in
            let start = try day(1)
            let bank = try await store.addAccount(name: "银行", kind: .bank, openingFen: 1_000_000, date: start)
            let credit = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 15, paymentDay: 26, payFromID: bank, date: start)
            try await store.record(.init(kind: .expense, amountFen: 300_000, accountID: credit), date: start)
            _ = try await store.addBill(name: "房租", amountFen: 500_000, dueOn: "2025-01-25")
            try await store.savePlanning(.init(cadence: .monthly(26), reserveFutureCredit: true))
            let protected = try await store.snapshot(on: start)
            #expect(protected.plan.projection?.dueFen == 0)
            #expect(protected.plan.projection?.extraDebtReserveFen == 300_000)
            #expect(protected.plan.projection?.projectedCashFen == 500_000)
            #expect(protected.plan.projection?.discretionaryFen == 200_000)

            try await store.savePlanning(.init(cadence: .monthly(26), reserveFutureCredit: false))
            let released = try await store.snapshot(on: start)
            #expect(released.plan.projection?.extraDebtReserveFen == 0)
            #expect(released.plan.projection?.projectedCashFen == 500_000)
            #expect(released.plan.projection?.discretionaryFen == 500_000)
            try await store.closeStatement(accountID: credit, closesOn: day(15), dueOn: day(26))
            let overdue = try await store.snapshot(on: day(27))
            #expect(overdue.plan.fixedPaymentsFen == 500_000)
            #expect(overdue.plan.projection?.dueFen == 300_000)
            #expect(overdue.plan.projection?.extraDebtReserveFen == 0)
            #expect(overdue.plan.projection?.discretionaryFen == 200_000)
            try await store.close()
        }
    }

    @Test func oneExistingExpenseCanSettleOnlyOneBillAndUndoReopensIt() async throws {
        try await withLedger { store, _ in
            let start = try day(1)
            let bank = try await store.addAccount(name: "银行", kind: .bank, openingFen: 200_000, date: start)
            try await store.savePlanning(.init(cadence: .monthly(26)))
            for name in ["房租", "车位"] {
                _ = try await store.addBill(name: name, amountFen: 50_000, dueOn: "2025-01-01", accountID: bank)
            }
            let entry = try await store.record(.init(kind: .expense, amountFen: 50_000, accountID: bank), date: start)
            let pending = try await store.snapshot(on: start)
            let rent = try #require(pending.plan.bills.first { $0.name == "房租" })
            let parking = try #require(pending.plan.bills.first { $0.name == "车位" })
            let request = UUID()
            for _ in 0..<2 { try await store.linkBill(rent, to: entry, requestID: request) }
            await #expect(throws: (any Error).self) {
                try await store.linkBill(parking, to: entry)
            }
            let linked = try await store.snapshot(on: start)
            #expect(linked.cashFen == 150_000)
            #expect(linked.entries.map(\.id) == [entry])
            #expect(linked.plan.bills.map(\.id) == [parking.id])
            #expect(linked.plan.projection?.discretionaryFen == 100_000)
            try await store.reverse(transactionID: entry)
            let undone = try await store.snapshot(on: start)
            #expect(undone.cashFen == 200_000)
            #expect(Set(undone.plan.bills.map(\.id)) == [rent.id, parking.id])
            #expect(undone.plan.fixedPaymentsFen == 100_000)
            #expect(undone.plan.projection?.discretionaryFen == 100_000)
            try await store.close()
        }
    }

    @Test func skippingFebruaryDoesNotShiftTheMonthlyAnchorOrStopTheSeries() async throws {
        try await withLedger { store, url in
            let bank = try await store.addAccount(name: "银行", kind: .bank, openingFen: 50_000, date: day(1))
            try await store.savePlanning(.init(cadence: .monthly(1)))
            _ = try await store.addBill(
                name: "会员", amountFen: 3_000, dueOn: "2025-01-31", accountID: bank, monthlyDay: 31)
            let january = try await store.snapshot(on: day(31))
            let first = try #require(january.plan.bills.first { $0.dueOn == "2025-01-31" })
            _ = try await store.payBill(first, from: bank, date: day(31))
            let february = try await store.snapshot(on: day(15, month: 2))
            let second = try #require(february.plan.bills.first { $0.dueOn == "2025-02-28" })
            #expect(february.plan.fixedPaymentsFen == 3_000)
            try await store.cancelBill(second)
            let skipped = try await store.snapshot(on: day(15, month: 2))
            #expect(skipped.plan.fixedPaymentsFen == 0)
            let march = try await store.snapshot(on: day(15, month: 3))
            let third = try #require(march.plan.bills.first { $0.dueOn == "2025-03-31" })
            #expect(march.plan.fixedPaymentsFen == 3_000)
            try await store.cancelBill(third, stopRepeating: true)
            try await store.close()
            let reopened = try await LedgerStore.open(at: url)
            let april = try await reopened.snapshot(on: day(15, month: 4))
            #expect(april.cashFen == 47_000)
            #expect(april.entries.count == 1)
            #expect(april.plan.bills.isEmpty)
            #expect(april.plan.fixedPaymentsFen == 0)
            try await reopened.close()
        }
    }

    @Test func creditSettlementMovesTheBillToUnbilledDebtWithoutCountingItTwice() async throws {
        try await withLedger { store, _ in
            let start = try day(1)
            let bank = try await store.addAccount(name: "银行卡", kind: .bank, openingFen: 50_000, date: start)
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 20, paymentDay: 10,
                payFromID: bank, date: start)
            let key = UUID()
            let root = try await store.addBill(
                name: "宽带", amountFen: 12_000, dueOn: "2025-01-03", accountID: bank, requestID: key)
            try await store.addBill(name: "宽带", amountFen: 12_000, dueOn: "2025-01-03", accountID: bank, requestID: key)
            await #expect(throws: LedgerError.mismatchedRetry) {
                try await store.addBill(name: "停车", amountFen: 12_000, dueOn: "2025-01-03", requestID: key)
            }
            let before = try await store.snapshot(on: start)
            #expect(before.plan.bills.count == 1)
            let bill = try #require(before.plan.bills.first)
            let tx = try await store.payBill(bill, from: card, date: start)
            await #expect(throws: PlanningError.staleBill) { try await store.payBill(bill, from: bank, date: start) }
            let paid = try await store.snapshot(on: start)
            #expect(paid.cashFen == 50_000 && paid.creditDebtFen == 12_000)
            #expect(paid.todayExpenseFen == 12_000 && paid.entries.first?.linkedBill?.id == root)
            #expect(paid.plan.bills.isEmpty && paid.plan.projection?.extraDebtReserveFen == 12_000)
            #expect(paid.plan.projection?.discretionaryFen == before.plan.projection?.discretionaryFen)
            let retry = UUID()
            await #expect(throws: PlanningError.staleBill) { try await store.unlinkBill(id: "wrong", from: tx) }
            try await store.unlinkBill(id: root, from: tx, requestID: retry)
            try await store.unlinkBill(id: root, from: tx, requestID: retry)
            let split = try await store.snapshot(on: start)
            #expect(split.entries.first?.linkedBill == nil)
            #expect(split.plan.fixedPaymentsFen == 12_000 && split.creditDebtFen == 12_000)
            try await store.linkBill(bill, to: tx)
            try await store.reverse(transactionID: tx)
            let undone = try await store.snapshot(on: start)
            #expect(undone.plan.bills == [bill] && undone.creditDebtFen == 0)
            #expect(undone.plan.projection?.discretionaryFen == 38_000)
            try await store.close()
        }
    }

    @Test func insufficientFundsAndBadMatchesLeaveNoPaymentOrOccurrence() async throws {
        try await withLedger { store, _ in
            let start = try day(1)
            let bank = try await store.addAccount(name: "卡", kind: .bank, openingFen: 1_500, date: start)
            try await store.addBill(name: "会员", amountFen: 2_000, dueOn: "2025-01-01", monthlyDay: 1)
            let state = try await store.snapshot(on: day(3, month: 2))
            #expect(state.plan.fixedPaymentsFen == 6_000)
            let bill = try #require(state.plan.bills.first { $0.dueOn == "2025-02-01" })
            let request = UUID()
            await #expect(throws: PlanningError.insufficientBalance) {
                try await store.payBill(bill, from: bank, requestID: request, date: start)
            }
            let income = try await store.record(.init(kind: .income, amountFen: 2_000, accountID: bank), date: start)
            let tiny = try await store.record(.init(kind: .expense, amountFen: 100, accountID: bank), date: start)
            for id in [income, tiny] {
                await #expect(throws: PlanningError.unmatchedExpense) { try await store.linkBill(bill, to: id) }
            }
            try await store.payBill(bill, from: bank, requestID: request, date: start)
            let paid = try await store.snapshot(on: day(3, month: 2))
            #expect(paid.plan.fixedPaymentsFen == 4_000 && paid.cashFen == 1_400)
            #expect(paid.entries.count == 3 && paid.entries.first?.linkedBill?.id == bill.id)
            try await store.reverse(transactionID: request.uuidString)
            let again = try await store.snapshot(on: day(3, month: 2))
            #expect(again.plan.bills == state.plan.bills)
            try await store.cancelBill(bill, stopRepeating: true)
            let stopped = try await store.snapshot(on: day(3, month: 4))
            #expect(stopped.plan.bills.map(\.dueOn) == ["2025-01-01"])
            try await store.close()
        }
    }

    @Test func manualPaymentCanConfirmOneMatchingBillWithoutLosingTagsOrReusingAnOldConfirmation() async throws {
        try await withLedger { store, url in
            let start = try day(1)
            let bank = try await store.addAccount(name: "银行", kind: .bank, openingFen: 500_000, date: start)
            let rentID = try await store.addBill(name: "房租", amountFen: 70_000, dueOn: "2025-01-02", accountID: bank)
            try await store.addBill(name: "车位", amountFen: 70_000, dueOn: "2025-01-02")
            let before = try await store.snapshot(on: start)
            let rent = try #require(before.plan.bills.first { $0.id == rentID })
            let parking = try #require(before.plan.bills.first { $0.id != rentID })
            let draft = EntryDraft(
                kind: .expense, amountFen: 70_000, accountID: bank, channel: "支付宝", memo: "一月房租", category: "居住")
            let key = UUID()
            var bad = draft
            bad.amountFen = 68_000
            let wrong = bad
            await #expect(throws: PlanningError.unmatchedExpense) {
                try await store.record(wrong, requestID: key, date: start, settling: rent)
            }
            let tx = try await store.record(draft, requestID: key, date: start, settling: rent)
            let paid = try await store.snapshot(on: start)
            #expect(paid.plan.bills == [parking] && paid.entries.count == 1)
            #expect(paid.cashFen == 430_000 && paid.entries.first?.draft == draft)
            #expect(paid.plan.projection?.discretionaryFen == before.plan.projection?.discretionaryFen)
            await #expect(throws: PlanningError.staleBill) {
                try await store.record(draft, date: start, settling: rent)
            }
            try await store.close()
            let reopened = try await LedgerStore.open(at: url)
            try await reopened.unlinkBill(id: rent.id, from: tx)
            let retry = try await reopened.record(draft, requestID: key, date: start, settling: rent)
            #expect(retry == tx)
            await #expect(throws: LedgerError.mismatchedRetry) {
                try await reopened.record(draft, requestID: key, date: start, settling: parking)
            }
            await #expect(throws: LedgerError.mismatchedRetry) {
                try await reopened.record(draft, requestID: key, date: start)
            }
            let unlinked = try await reopened.snapshot(on: start)
            #expect(unlinked.entries.count == 1 && unlinked.entries.first?.linkedBill == nil)
            #expect(unlinked.plan.bills.count == 2 && unlinked.cashFen == 430_000)
            try await reopened.close()
        }
    }
}
