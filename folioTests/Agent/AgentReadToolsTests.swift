import Foundation
import Testing

@testable import folio

struct AgentReadToolsTests {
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
        let trial = try tools.simulate(AgentScenario(amountFen: 10_000, payment: .cash))
        #expect(trial.projection.discretionaryFen == 494_000)
        #expect(throws: LedgerError.invalidAccount) {
            try tools.simulate(AgentScenario(amountFen: 10_000, payment: .account("missing")))
        }
        #expect(throws: LedgerError.invalidAccount) {
            try tools.simulate(AgentScenario(amountFen: 10_000, payment: .credit("missing")))
        }
        let second = try await AgentDemo.snapshot()
        #expect(second.accounts.first?.id != snapshot.accounts.first?.id)
        #expect(second.cashFen == snapshot.cashFen)
        #expect(second.imports.pending.count == 3)
    }
}
