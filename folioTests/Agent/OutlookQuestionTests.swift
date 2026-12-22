import Foundation
import Testing

@testable import folio

struct OutlookQuestionTests {
    @Test func futureCashUsesTheSelectedHorizonAndRequiresOptInForRanking() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let today = try #require(CreditCycle.date("2025-03-01"))
            try await store.addBill(name: "房租", amountFen: 600_000, dueOn: "2025-04-15")
            let snapshot = try await store.snapshot(on: today)
            let report = try await AgentCoordinator.analyze(snapshot)
            #expect(!report.signals.contains(.cashGap))
            #expect(report.outlookSignals.contains(.outlookGap))
            #expect(report.homeSignal == .outlookGap)
            #expect(report.headline(for: .outlookGap)?.contains("04-15") == true)
            #expect(!report.previewSelection(retaining: nil).contains(.outlookGap))
            #expect(report.previewSelection(retaining: [.outlookGap]) == [.outlookGap])

            let short = try await AgentCoordinator.answer("未来 30 天现金流怎么样？", in: snapshot)
            let gap = try await AgentCoordinator.answer("接下来60天有现金缺口吗？", in: snapshot)
            let plan = try await AgentCoordinator.answer("未来90天怎么规划？", in: snapshot)
            let pressure = try await AgentCoordinator.answer("未来90天还款压力大吗", in: snapshot)
            let bills = try await AgentCoordinator.answer("未来60天固定支出有多少？", in: snapshot)
            let guidance = try #require(report.outlook?.guidance.first)
            #expect(short.answer.amountFen == 500_000)
            #expect(gap.answer.amountFen == 100_000 && gap.answer.summary.contains("2025-04-15"))
            #expect(plan.answer.amountFen == report.outlook?.remainingFen)
            #expect(plan.answer.insight?.contains(guidance) == true)
            #expect(pressure.answer.amountFen == 0)
            #expect(bills.answer.amountFen == 600_000 && bills.answer.destination == .outlook(60))
            #expect(QuestionSketch("未来90天还款压力大吗") == nil)
            for invalid in ["未来45天现金流", "未来9 0天现金流", "未来60天工资卡现金流", "未来90天自动还款"] {
                #expect(throws: QuestionClarification.self) { try QuestionParser.parse(invalid, in: snapshot) }
            }
        }
    }
}
