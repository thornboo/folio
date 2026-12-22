import Foundation
import Testing

@testable import folio

struct BudgetQuestionTests {
    @Test func localQuestionsRespectBudgetScopeAndSmallSpendingDates() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let today = try #require(CreditCycle.date("2025-03-01"))
            let earlier = try #require(CreditCycle.date("2025-01-02"))
            let account = try #require(try await store.snapshot().accounts.first?.id)
            try await store.record(.init(kind: .expense, amountFen: 500, accountID: account), date: earlier)
            try await store.record(.init(kind: .expense, amountFen: 12_000, accountID: account), date: today)
            try await store.addBudget(.init(cycle: .monthly, scope: .init(), limitFen: 10_000), date: today)
            try await store.addBudget(.init(cycle: .weekly, scope: .init(), limitFen: 20_000), date: today)
            let snapshot = try await store.snapshot(on: today)
            let all = try await AgentCoordinator.answer("我的预算还剩多少？", in: snapshot)
            let budget = try await AgentCoordinator.answer("月度 · 总预算还剩多少？", in: snapshot)
            let over = try await AgentCoordinator.answer("哪些预算超支了？", in: snapshot)
            let small = try await AgentCoordinator.answer("近90天小额消费有多少？", in: snapshot)
            #expect(all.answer.rows.count == 2 && all.answer.amountFen == nil)
            #expect(budget.answer.amountFen == -2000 && budget.answer.destination == .budgets)
            #expect(over.answer.rows.count == 1 && over.answer.amountFen == nil)
            #expect(small.answer.amountFen == 500)
            #expect(try await AgentCoordinator.answer("预算怎么调整？", in: snapshot).answer.destination == .budgets)
            let due = try await AgentCoordinator.answer("近期哪些订阅要续费？", in: snapshot)
            #expect(due.answer.destination == .subscriptions && due.answer.rows.isEmpty)
            for text in ["预算还能花多少", "订阅要付多少", "近90天小额消费"] {
                #expect(QuestionSketch(text) == nil)
            }
            #expect(throws: QuestionClarification.self) { try QuestionParser.parse("把预算调成500", in: snapshot) }
        }
    }
}
