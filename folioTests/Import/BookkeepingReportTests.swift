import Foundation
import Testing

@testable import folio

@MainActor struct BookkeepingReportTests {
    private func post(_ f: RulesFixture) async throws -> ImportBatch {
        let ledger = f.ledger
        let book = try await ledger.postingBook()
        let account = try #require(book.accounts.first { $0.name == "工资卡" })
        try await ledger.enablePosting(
            .init(
                provider: .wechat, accountID: account.id, merchant: nil, input: .statements,
                singleFen: 3000, dailyFen: 4000, monthlyFen: 5000, days: nil),
            in: book)
        try f.setTime("2025-01-08 12:00:00")
        let order = f.bill("DAY-001", "16.80")
        let rows = [order, order, f.bill("DAY-002", "8", merchant: "陌生商户")]
        let file = ShareFile(
            batch: UUID(), index: 0, digest: StatementValues.digest(rows), kind: .csv,
            received: Date(timeIntervalSince1970: TimeInterval(ledger.ruleClock.read().seconds)), size: 200)
        let payload = try await f.preview(rows).document
        let policy = try await ledger.postingBook().policy
        _ = try await ledger.postShared(.statement(file, payload), policy: policy)
        return try #require(try f.data.imports.batches.first { $0.standing != nil })
    }

    @Test func usesTheProcessingDayAndExcludesUndoneBatches() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let batch = try await post(f)
        let data = try f.data
        let report = BookkeepingReport(snapshot: data, now: batch.createdAt)
        #expect(report.automaticCount == 1 && report.automaticFen == 1680)
        #expect(report.duplicates == 1 && report.processedCount == 1)
        #expect(report.automatic.first?.source == .wechat)
        let start = PostingUsage.startOfDay(Int64(batch.createdAt.timeIntervalSince1970))
        let next = Date(timeIntervalSince1970: TimeInterval(start + 86400))
        #expect(!BookkeepingReport(snapshot: data, now: next).hasActivity)
        try await f.ledger.save { try await $0.undoImport(batch.id) }
        #expect(try !BookkeepingReport(snapshot: f.data, now: batch.createdAt).hasActivity)
    }

    @Test func manualReplacementNeverRevivesAnAutomaticCharge() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let batch = try await post(f)
        let id = try #require(batch.standing?.first?.transactionID)
        try await f.ledger.save { _ = try await $0.reverse(transactionID: id) }
        let before = try f.data
        #expect(before.imports.postedToday(at: batch.createdAt) == nil)
        let held = try #require(before.imports.pending.first { $0.line.amountFen == 1680 })
        let account = try #require(held.accountID)
        try await f.ledger.save {
            try await $0.resolveImport(held, as: .record(.expense, account: account, category: nil))
        }
        let after = try f.data
        let replacement = try #require(after.imports.linked.values.joined().first { $0.id == held.id })
        let time = try #require(replacement.linkedAt)
        let current = BookkeepingReport(snapshot: after, now: time)
        #expect(current.manualCount == BookkeepingReport(snapshot: before, now: time).manualCount + 1)
        #expect(current.automaticCount == 0 && after.imports.postedToday(at: batch.createdAt) == nil)
        let book = try await f.ledger.postingBook()
        let rule = try #require(book.rules.first)
        #expect(book.usage(for: rule).todayFen == 1680)
    }

    @Test func twoStatementLinksSettleOnePayment() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let batch = try await post(f)
        let id = try #require(batch.standing?.first?.transactionID)
        let inbox = try f.data.imports
        var source = try #require(inbox.linked[id]?.first)
        source.linkedAt = batch.createdAt
        source.createdOnLink = false
        source.settlesNotice = true
        let linked = ImportInbox(pending: [], batches: [batch], linked: [id: [source, source]])
        let report = BookkeepingReport(inbox: linked, now: batch.createdAt)
        #expect(report.linkedCount == 1 && report.settledCount == 1)
        #expect(report.processedCount == 1 && report.manualCount == 0)
        #expect(report.automaticFen == 1680)
    }
}
