import Foundation
import Testing

@testable import folio

struct AgentReadToolsTests {
    @Test func dateOnlyBankIncomeCannotBeCreditedAgainAsAWalletRefund() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            try await AgentTestLedger.load([AgentTestLedger.lunch, AgentTestLedger.refund], into: store)
            try await AgentTestLedger.load(
                ["2025-01-02,银行入账,收入,8.50,工资卡,成功,BANK001"], into: store, source: .bank)
            let before = try await store.snapshot()
            let income = try #require(before.imports.pending.first { $0.source == .bank })
            let wallet = try #require(before.imports.pending.first { $0.reason == .refund })
            let account = try #require(before.accounts.first)
            let original = try #require(before.entries.first)
            #expect(income.line.dateOnly)
            try await store.resolveImport(income, as: .record(.income, account: account.id, category: nil))
            let funded = try await store.snapshot()
            #expect(AgentReadTools(snapshot: funded).candidates(for: wallet).kind == .possibleReturn)
            await #expect(throws: ImportError.possibleReturn) {
                try await store.resolveImport(wallet, as: .refund(expense: original.id))
            }
            #expect(try await store.snapshot().cashFen == funded.cashFen)
        }
    }

    @Test func eitherOrderOfBankAndWalletImportsRetainsTheWalletRefund() async throws {
        for bankFirst in [true, false] {
            try await AgentTestLedger.withLedger { store, _ in
                let bank = AgentTestLedger.lunch.replacingOccurrences(of: "WX001", with: "BANK01")
                if bankFirst { try await AgentTestLedger.load([bank], into: store, source: .bank) }
                try await AgentTestLedger.load([AgentTestLedger.lunch, AgentTestLedger.refund], into: store)
                if !bankFirst { try await AgentTestLedger.load([bank], into: store, source: .bank) }
                let data = try await store.snapshot()
                let event = try #require(data.imports.pending.first { $0.reason == .refund })
                #expect(data.entries.count == 1 && data.imports.pending.count == 1)
                #expect(AgentReadTools(snapshot: data).candidates(for: event).kind == .refund)
            }
        }
    }

    @Test func repeatedExternalOrderAcrossWalletScopesCannotOfferALink() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let bank = AgentTestLedger.lunch.replacingOccurrences(of: "WX001", with: "BANK-01")
            try await AgentTestLedger.load([AgentTestLedger.lunch], into: store, alias: "个人")
            try await AgentTestLedger.load([bank], into: store, source: .bank)
            try await AgentTestLedger.load([AgentTestLedger.lunch], into: store, alias: "工作")
            let data = try await store.snapshot()
            let conflict = try #require(data.imports.pending.first)
            #expect(AgentReadTools(snapshot: data).candidates(for: conflict).transactionID == nil)
        }
    }

    @Test func bankReceiptWithOtherSamePriceSpendingOnlyPointsToTheVerifiedMerchant() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            try await AgentTestLedger.load([AgentTestLedger.lunch], into: store)
            let original = try #require(try await store.snapshot().entries.first)
            _ = try await store.record(
                .init(kind: .expense, amountFen: original.amountFen, accountID: original.draft.accountID, memo: "书店"),
                date: original.occurredAt)
            let bank = AgentTestLedger.lunch.replacingOccurrences(of: "WX001", with: "BANK01")
            try await AgentTestLedger.load([bank], into: store, source: .bank)
            let data = try await store.snapshot()
            let event = try #require(data.imports.pending.first)
            let suggestion = AgentReadTools(snapshot: data).candidates(for: event)
            #expect(suggestion.kind == .link && suggestion.transactionID == original.id)
            #expect(data.imports.linked[original.id]?.count == 1 && data.imports.pending.count == 1)
        }
    }

    @Test func cashAndCreditTrialsRespectSavingsAlreadyMovedToAnotherCard() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let wage = try #require(try await store.snapshot().accounts.first?.id)
            let other = try await store.addAccount(name: "储蓄卡", kind: .bank, openingFen: 0)
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, limitFen: 5_000, statementDay: 1, paymentDay: 10, payFromID: wage)
            try await store.addSavingsGoal(.init(name: "旅行"))
            let empty = try #require(try await store.snapshot().savings.goals.first)
            try await store.applySavings(.reserve(accountID: wage, amountFen: 50_000), to: empty)
            let held = try #require(try await store.snapshot().savings.goals.first)
            let id = try await store.record(
                .init(kind: .transfer, amountFen: 80_000, accountID: wage, destinationID: other))
            try await store.applySavings(.transfer(entryID: id, amountFen: 70_000, movedFen: 50_000), to: held)
            let data = try await store.snapshot()
            let tools = AgentReadTools(snapshot: data)
            #expect(tools.available?.discretionaryFen == 430_000 && data.savings.totalFen == 70_000)
            let cash = try await AgentCoordinator.simulate(.init(amountFen: 10_000, payment: .account(wage)), in: data)
            #expect(cash.projection.discretionaryFen == 420_000)
            let credit = try await AgentCoordinator.simulate(.init(amountFen: 10_000, payment: .credit(card)), in: data)
            let native = try data.plan.simulate(amountFen: 10_000, credit: data.creditAccounts.first)
            #expect(credit.exceedsLimit && credit.dueOn != nil && credit.dueOn == native.dueOn)
            #expect(credit.projection.discretionaryFen == native.projection.discretionaryFen)
            #expect(try await store.snapshot().cashFen == 500_000)
        }
    }

    @Test func competingClaimsDoNotPromiseMoreThanOneExpenseCanCover() async throws {
        for (amount, expected) in [("20.00", AgentFinding.Kind.ambiguous), ("8.50", .refund)] {
            try await AgentTestLedger.withLedger { store, _ in
                let refund = AgentTestLedger.refund.replacingOccurrences(of: "8.50", with: amount)
                try await AgentTestLedger.load([AgentTestLedger.lunch, refund], into: store)
                try await AgentTestLedger.load([refund.replacingOccurrences(of: "WX002", with: "WX003")], into: store)
                let snapshot = try await store.snapshot()
                let tools = AgentReadTools(snapshot: snapshot)
                let results = snapshot.imports.pending.map(tools.candidates)
                #expect(results.count == 2 && results.allSatisfy { $0.kind == expected })
                let past = try #require(CreditCycle.date("2025-01-01"))
                let before = AgentReadTools(snapshot: snapshot, now: past)
                #expect(snapshot.imports.pending.map(before.candidates).allSatisfy { $0.kind == .review })
            }
        }
        try await AgentTestLedger.withLedger { store, _ in
            try await AgentTestLedger.load([AgentTestLedger.lunch], into: store)
            let rows = ["B01", "B02"].map { AgentTestLedger.lunch.replacingOccurrences(of: "WX001", with: $0) }
            try await AgentTestLedger.load(rows, into: store, source: .bank)
            let snapshot = try await store.snapshot()
            let results = snapshot.imports.pending.map(AgentReadTools(snapshot: snapshot).candidates)
            #expect(results.count == 2 && results.allSatisfy { $0.kind == .ambiguous && $0.transactionID == nil })
        }
    }

    @Test func anExistingBankCreditBlocksASecondRefundAndUndoDropsTheBatch() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let purchase = try await AgentTestLedger.load([AgentTestLedger.lunch, AgentTestLedger.refund], into: store)
            let initial = try await store.snapshot()
            let event = try #require(initial.imports.pending.first)
            #expect(AgentReadTools(snapshot: initial).candidates(for: event).kind == .refund)
            let credit = try await AgentTestLedger.load(
                ["2025-01-02 12:49:22,银行入账,收入,8.50,工资卡,成功,BANK001"], into: store, source: .bank)
            let tools = AgentReadTools(snapshot: try await store.snapshot())
            let result = tools.candidates(for: event)
            #expect(result.kind == .possibleReturn && result.transactionID == nil)
            try await store.undoImport(credit)
            try await store.undoImport(purchase)
            #expect(AgentReadTools(snapshot: try await store.snapshot()).batches.isEmpty)
        }
    }

    @Test func ambiguousOrUnrelatedRefundsDoNotSelectAnExpense() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let second = AgentTestLedger.lunch.replacingOccurrences(of: "WX001", with: "WX003")
            try await AgentTestLedger.load([AgentTestLedger.lunch, second, AgentTestLedger.refund], into: store)
            let data = try await store.snapshot()
            let event = try #require(data.imports.pending.first)
            let result = AgentReadTools(snapshot: data).candidates(for: event)
            #expect(result.kind == .ambiguous && result.transactionID == nil)
        }
        try await AgentTestLedger.withLedger { store, _ in
            try await AgentTestLedger.load([AgentTestLedger.lunch], into: store)
            try await AgentTestLedger.load([AgentTestLedger.refund], into: store, alias: "另一个账号")
            let data = try await store.snapshot()
            let event = try #require(data.imports.pending.first)
            #expect(AgentReadTools(snapshot: data).candidates(for: event).kind == .review)
        }
    }

    @Test func syntheticFilesRunThroughTheRealImporterAndStayIsolated() async throws {
        let snapshot = try await AgentDemo.snapshot()
        let tools = AgentReadTools(snapshot: snapshot)
        #expect(snapshot.plan.window.today == "2025-01-02")
        #expect(snapshot.cashFen == 504_000)
        #expect(snapshot.todayExpenseFen == 6_000)
        #expect(tools.batches.count == 4)
        #expect(tools.batches.reduce(0) { $0 + $1.batch.added } == 5)
        #expect(tools.batches.reduce(0) { $0 + $1.batch.matched } == 1)
        #expect(tools.batches.reduce(0) { $0 + $1.batch.duplicate } == 1)
        #expect(tools.batches.reduce(0) { $0 + $1.batch.skipped } == 1)
        #expect(tools.sharedExpenses.count == 1)
        let coffee = try #require(tools.sharedExpenses.first)
        #expect(coffee.entry.amountFen == 1_680)
        #expect(coffee.sources == [.alipay, .bank])
        let findings = tools.batches.flatMap(\.events).map(tools.candidates)
        #expect(findings.count == 3)
        #expect(findings.filter { $0.kind == .review }.count == 2)
        let refund = try #require(findings.first { $0.kind == .refund })
        let original = try #require(snapshot.entries.first { $0.id == refund.transactionID })
        #expect(original.memo == "云朵面馆")
        #expect(original.amountFen == 2_850)
        #expect(try tools.smallSpending(limitFen: 3_000).totalFen == 6_000)
        #expect(try tools.smallSpending(limitFen: 1_000).totalFen == 320)
        #expect(tools.available?.discretionaryFen == snapshot.plan.projection?.discretionaryFen)
        let trial = try AgentReadTools.simulate(AgentScenario(amountFen: 10_000, payment: .cash), in: snapshot)
        #expect(trial.projection.discretionaryFen == 494_000)
        #expect(throws: LedgerError.invalidAccount) {
            try AgentReadTools.simulate(AgentScenario(amountFen: 10_000, payment: .account("missing")), in: snapshot)
        }
        #expect(throws: LedgerError.invalidAccount) {
            try AgentReadTools.simulate(AgentScenario(amountFen: 10_000, payment: .credit("missing")), in: snapshot)
        }
        let second = try await AgentDemo.snapshot()
        #expect(second.accounts.first?.id != snapshot.accounts.first?.id)
        #expect(second.cashFen == snapshot.cashFen)
        #expect(second.imports.pending.count == 3)
    }
}
