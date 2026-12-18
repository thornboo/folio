import Foundation
import Testing
import UIKit

@testable import folio

struct ShareFolderTests {
    @MainActor
    @Test func oneScreenshotAndAStatementShareAnEventWithoutSpendingTwice() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let ledger = f.ledger
        ledger.ruleClock = RuleClock()
        let inbox = ledger.inbox
        let before = try f.data
        let root = try #require(ledger.shareRoot)
        let writer = try ShareWriter(root: root)
        let csv = """
            交易时间,交易对方,收/支,金额,收/付款方式,交易状态,交易订单号
            \(BusinessDay.local(Date())) 00:00:01,蓝湾咖啡,支出,23.50,工资卡,交易成功,202601160123456789
            """
        try writer.append(data: Data(csv.utf8), suggestedName: "bill.csv", type: nil)
        try writer.append(data: ReceiptVisionTests.sample(), suggestedName: nil, type: .image)
        try writer.publish()
        await inbox.load(in: ledger, snapshot: before)
        let statement = try #require(inbox.batches.first { !$0.photos })
        let photo = try #require(inbox.batches.first { $0.photos })
        #expect(inbox.count == 2)
        #expect(inbox.summaries[statement.id]?.overlap == 1)
        #expect(try f.data.revision == before.revision)
        let document = try await inbox.statement(statement, source: nil, alias: "")
        let bank = try #require(before.accounts.first { $0.name == "工资卡" })
        let grant = try await ledger.prepareInboxStatement(
            document, limits: ReceiptLimits(accounts: [bank.id], singleFen: 3000, totalFen: 3000))
        try await ledger.commitInboxStatement(grant)
        await inbox.remove(statement.files)
        await inbox.load(in: ledger, snapshot: try f.data)
        #expect(inbox.count == 1 && inbox.summaries[photo.id]?.duplicatesOnly == true)
        #expect(try f.data.cashFen == before.cashFen.map { $0 - 2350 })
        await inbox.remove(photo.files)
        #expect(try ShareFolder(root: root).files().isEmpty)
    }

    @MainActor
    @Test func aSharePublishesOnceAndOnlyCompletedItemsAreRemoved() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try ShareFolder(root: root)
        let csv = Data("日期,金额\n2026-10-12,23.50".utf8)
        let photo = UIGraphicsImageRenderer(size: .init(width: 12, height: 16)).pngData { context in
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 8))
        }
        let writer = try ShareWriter(root: root)
        try writer.append(data: photo, suggestedName: nil, type: .image)
        try writer.append(data: csv, suggestedName: "../private.csv", type: nil)
        try writer.append(data: photo, suggestedName: nil, type: .image)
        #expect(try folder.files().isEmpty)
        try writer.publish()
        let retry = try ShareWriter(root: root)
        try retry.append(data: csv, suggestedName: nil, type: .commaSeparatedText)
        try retry.publish()
        let entries = try folder.files()
        #expect(entries.map(\.kind) == [.image, .csv])
        let first = try #require(entries.first)
        let last = try #require(entries.last)
        #expect(try folder.data(for: first) == photo)
        #expect(first.digest == StatementValues.hash(photo))
        #expect(first.batch == last.batch)
        try folder.remove([first])
        #expect(try folder.data(for: last) == csv)
        #expect(try folder.files() == [last])
        try Data(repeating: 1, count: csv.count).write(
            to: root.appending(path: last.batch.uuidString).appending(path: last.name))
        #expect(throws: ShareFailure.changed) { try folder.data(for: last) }
        try folder.remove([last])
        #expect(try folder.files().isEmpty)
    }

    @Test func cancellationAndInvalidAttachmentsLeaveNothingVisible() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = try ShareWriter(root: root)
        try writer.append(data: Data("a\tb".utf8), suggestedName: "items.TSV", type: nil)
        #expect(throws: ShareFailure.unsupported) {
            try writer.append(data: Data("not an image".utf8), suggestedName: "bill.png", type: .png)
        }
        writer.cancel()
        #expect(throws: ShareFailure.self) { try writer.publish() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }
}
