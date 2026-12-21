import Foundation
import Testing

@testable import folio

@MainActor struct BatchReconciliationTests {
    private final class Resources: NSObject {}

    @Test func splitExportsRememberGapsWithoutAssumingMissingSpending() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let today = "2025-02-01"
        var schedule = ReconciliationSchedule()
        schedule.configure(.monthly, sources: [.alipay, .wechat], today: today)
        let due = try #require(schedule.due(on: today, inbox: f.data.imports))
        func statement(_ title: String, day: String) throws -> StatementDocument {
            let file = """
                支付宝个人账单
                \(title)
                交易时间,交易对方,收/支,金额,收/付款方式,交易状态,交易订单号
                2025-01-\(day) 12:00:00,云朵便利店,支出,15,工资卡,交易成功,SALE-\(day)
                """
            return try StatementReader.decode(Data(file.utf8), format: "csv")
        }
        let start = try statement("起始时间：[2025-01-01 00:00:00] 终止时间：[2025-01-10 23:59:59]", day: "06")
        let end = try statement("账单周期：2025/01/15 至 2025/01/31", day: "24")
        let fill = try statement("开始日期,2025-01-10\n结束日期,2025-01-16", day: "12")
        #expect(try statement("导出时间：2025-01-31", day: "05").declaredPeriod == nil)
        #expect(try statement("交易时间范围：2025-01-01 至 2025-01-03", day: "05").declaredPeriod == nil)
        #expect(try statement("账单周期：2025-01-01 至 2025-01-31\n交易类型：仅支出", day: "05").declaredPeriod == nil)
        #expect(try statement("起始时间：2025-01-01 14:00:00 终止时间：2025-01-31", day: "05").declaredPeriod == nil)

        for document in [start, end] {
            let plan = try await f.ledger.previewReconciliation([document], choices: .init(period: due.period))
            try await f.ledger.commitReconciliation(plan)
            schedule.record(plan, for: due, inbox: try f.data.imports, today: today)
        }
        let restored = try JSONDecoder().decode(ReconciliationSchedule.self, from: JSONEncoder().encode(schedule))
        let current = try f.data.imports
        let ranges = restored.coverage(for: nil, due: due, inbox: current)
        #expect(ranges.first?.gaps == [ReconciliationPeriod(start: "2025-01-11", end: "2025-01-14")])
        #expect(ranges.last?.hasFiles == false)
        let preview = try await f.ledger.previewReconciliation([fill])
        let complete = restored.coverage(for: preview, due: due, inbox: current)
        #expect(complete.filter(\.canSuggest).map(\.source) == [.alipay])
        #expect(restored.due(on: today, inbox: current) == due)
        let last = try #require(current.batches.first { $0.source == .alipay })
        try await f.ledger.save { try await $0.undoImport(last.id) }
        let afterUndo = restored.coverage(for: nil, due: due, inbox: try f.data.imports)
        #expect(afterUndo.first?.gaps == [ReconciliationPeriod(start: "2025-01-11", end: "2025-01-31")])
    }

    @Test func missedPeriodsStayOpenPerSourceAndUndoReopensThePeriod() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let inbox = try f.data.imports
        let first = ReconciliationPeriod(start: "2024-12-30", end: "2025-01-05")
        let second = ReconciliationPeriod(start: "2025-01-06", end: "2025-01-12")
        let source = try #require(inbox.batches.first?.source)
        let other: StatementSource = source == .alipay ? .wechat : .alipay
        var schedule = ReconciliationSchedule()
        #expect(!schedule.status(on: "2025-01-06", inbox: inbox).estimated)
        #expect(schedule.status(on: "2025-01-06", inbox: inbox, incoming: 1).estimated)
        schedule.configure(.weekly, sources: [source, other], today: "2025-01-06")
        let today = "2025-01-23"
        let due = try #require(schedule.due(on: today, inbox: inbox))
        #expect(due.period == first)
        try schedule.complete(due, sources: [source], inbox: inbox, today: today)
        let remaining = try #require(schedule.due(on: today, inbox: inbox))
        #expect(remaining.period == first && remaining.sources == [other])
        try schedule.complete(remaining, sources: [other], inbox: inbox, today: today)
        let current = schedule.status(on: "2025-01-06", inbox: inbox)
        #expect(!current.estimated && current.channels.allSatisfy { $0.verifiedThrough == first.end })
        let next = try #require(schedule.due(on: today, inbox: inbox))
        #expect(next.period == second)
        try schedule.complete(next, sources: [source, other], inbox: inbox, today: today)
        try await f.ledger.save { try await $0.undoImport(inbox.batches[0].id) }
        let status = schedule.status(on: today, inbox: try f.data.imports)
        let reopened = try #require(status.due)
        #expect(reopened.period == first && reopened.sources == [source])
        #expect(status.estimated && status.channels.first { $0.source == source }?.verifiedThrough == nil)
        #expect(status.channels.first { $0.source == other }?.verifiedThrough == second.end)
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
        let status = ReconciliationSchedule().status(on: "2025-02-01", inbox: after.imports)
        #expect(status.estimated && status.pending == 3 && status.due == nil)
        #expect(status.channels.allSatisfy { !$0.tracked && $0.verifiedThrough == nil })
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
