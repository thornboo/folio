import Foundation
import Testing

@testable import folio

@MainActor struct BatchReconciliationTests {
    private final class Resources: NSObject {}

    @Test func missedPeriodsStayOpenPerSourceAndUndoReopensThePeriod() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let inbox = try f.data.imports
        let first = ReconciliationPeriod(start: "2024-12-30", end: "2025-01-05")
        let second = ReconciliationPeriod(start: "2025-01-06", end: "2025-01-12")
        let source = try #require(inbox.batches.first?.source)
        let other: StatementSource = source == .alipay ? .wechat : .alipay
        var schedule = ReconciliationSchedule()
        schedule.configure(.weekly, sources: [source, other], today: "2025-01-06")
        let today = "2025-01-23"
        let due = try #require(schedule.due(on: today, inbox: inbox))
        #expect(due.period == first)
        try schedule.complete(due, sources: [source], inbox: inbox, today: today)
        let remaining = try #require(schedule.due(on: today, inbox: inbox))
        #expect(remaining.period == first && remaining.sources == [other])
        try schedule.complete(remaining, sources: [other], inbox: inbox, today: today)
        #expect(schedule.due(on: today, inbox: inbox)?.period == second)
        try await f.ledger.save { try await $0.undoImport(inbox.batches[0].id) }
        let reopened = try #require(schedule.due(on: today, inbox: f.data.imports))
        #expect(reopened.period == first && reopened.sources == [source])
        #expect(ReconciliationCadence.monthly.lastClosed(on: "2024-03-01")?.end == "2024-02-29")
    }

    @Test func fourExportsCommitOnceRegardlessOfSelectionOrder() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let files = ["02-bank.csv", "04-unionpay.csv", "03-wechat.xlsx", "01-alipay.csv", "02-bank.csv"]
        let urls = try files.map { name in
            try #require(Bundle(for: Resources.self).url(forResource: name, withExtension: nil))
        }
        let docs = try await StatementBatchReader.read(urls)
        let before = try f.data
        let plan = try await f.ledger.previewReconciliation(docs)
        #expect(plan.newCount == 5 && plan.matches == 1 && plan.pending == 3 && plan.duplicates == 3)
        #expect(try f.data.revision == before.revision)
        try await f.ledger.commitReconciliation(plan)
        let after = try f.data
        #expect(after.cashFen == before.cashFen.map { $0 + 4000 })
        let coffee = try #require(after.entries.first { $0.memo == "云朵咖啡" })
        #expect(after.imports.linked[coffee.id]?.count == 2)
        #expect(after.imports.batches.count { $0.reconciliationID == plan.id.uuidString } == 4)
        let again = try await f.ledger.previewReconciliation(Array(docs.reversed()))
        #expect(again.importCount == 0 && again.duplicates == 12)
        await #expect(throws: AgentFailure.self) { try await f.ledger.commitReconciliation(plan) }
        #expect(try f.data.revision == after.revision)
    }

    @Test func bankMirrorsThreeWalletsAndThePeriodExcludesOtherRows() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let bank = try await f.preview(
            [
                "2025-01-03 10:00:40,支付宝-商店甲,支出,16.80,工资卡,成功,B01",
                "2025-01-03 11:00:40,财付通-微信支付-商店乙,支出,25,工资卡,成功,B02",
                "2025-01-03 12:00:40,云闪付-商店丙,支出,33,工资卡,成功,B03",
                "2025-01-04 12:00:00,商店丁,支出,10,工资卡,成功,B04",
            ], source: .bank
        ).document
        let ali = try await f.preview(["2025-01-03 10:00:00,商店甲,支出,16.80,工资卡,成功,A01"], source: .alipay).document
        let wx = try await f.preview(["2025-01-03 11:00:00,商店乙,支出,25,工资卡,成功,W01"]).document
        let union = try await f.preview(["2025-01-03 12:00:00,商店丙,支出,33,工资卡,成功,U01"], source: .unionPay).document
        let documents = [bank, wx, ali, union]
        let period = ReconciliationPeriod(start: "2025-01-03", end: "2025-01-03")
        let before = try f.data
        let plan = try await f.ledger.previewReconciliation(documents, choices: .init(period: period))
        #expect(plan.outside == 1 && plan.matches == 3 && plan.newCount == 3 && plan.pending == 0)
        try await f.ledger.commitReconciliation(plan)
        #expect(try f.data.cashFen == before.cashFen.map { $0 - 7480 })
        let missing = try await f.ledger.previewReconciliation(documents)
        #expect(missing.newCount == 1 && missing.duplicates == 6 && missing.matches == 0)
    }
}
