import Foundation
import Testing
import UniformTypeIdentifiers

@testable import folio

@MainActor struct StatementArchiveTests {
    private final class Resources: NSObject {}

    // Synthetic CSV exports packaged independently by Info-ZIP and bsdtar (AES-256).
    private func sample(_ name: String) throws -> URL {
        try #require(Bundle(for: Resources.self).url(forResource: name, withExtension: "zip"))
    }

    @Test func unlockEachArchiveAndOnlyBookNewPayments() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let before = try f.data
        let urls = [try sample("06-wallet-bank"), try sample("07-bank-aes")]
        let first = try await StatementBatchReader.prepare(urls)
        #expect(first.lockedNumber == 1 && first.result == nil)
        let second = try await first.unlocking(password: "123456")
        #expect(second.lockedNumber == 2 && second.result == nil)
        await #expect(throws: (any Error).self) { try await second.unlocking(password: "incorrect") }
        #expect(try f.data.revision == before.revision)
        let ready = try await second.unlocking(password: "654321")
        let documents = try #require(ready.result?.documents)
        #expect(documents.map(\.source) == [.bank, .alipay, .bank])
        let plan = try await f.ledger.previewReconciliation(documents)
        #expect(plan.newCount == 1 && plan.matches == 1 && plan.repeatedInSelection == 1)
        try await f.ledger.commitReconciliation(plan)
        let recorded = try f.data
        #expect(recorded.cashFen == before.cashFen.map { $0 - 1680 })
        let repeated = try await f.ledger.previewReconciliation(documents)
        #expect(repeated.importCount == 0 && repeated.duplicates == 3 && repeated.repeatedInSelection == 1)

        let earlier = try await f.preview(
            ["2025-01-04 13:00:00,云朵面馆,支出,10,工资卡,成功,ALI-EARLIER"], source: .alipay
        ).document
        let increment = try await f.ledger.previewReconciliation(documents + [earlier])
        #expect(increment.newCount == 1 && increment.duplicates == 3)
        try await f.ledger.commitReconciliation(increment)
        #expect(try f.data.cashFen == recorded.cashFen.map { $0 - 1000 })
    }

    @Test func sharedArchiveIsRemovedOnlyAfterEveryMemberAndMailStaysManual() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let root = try #require(f.ledger.shareRoot)
        let data = try Data(contentsOf: sample("06-wallet-bank"))
        let writer = try ShareWriter(root: root)
        try writer.append(data: data, suggestedName: nil, type: .zip)
        try writer.publish()
        let inbox = f.ledger.inbox
        await inbox.load(in: f.ledger, snapshot: try f.data)
        #expect(inbox.count == 1 && inbox.summaries.isEmpty && inbox.errors.isEmpty)
        let batch = try await inbox.statements(inbox.batches)
        let ready = try await batch.unlocking(password: "123456")
        let result = try #require(ready.result)
        #expect(result.files.count == 2)
        let plan = try await f.ledger.previewReconciliation(result.documents)
        #expect(plan.removableFiles(result.files).count == 1)
        var partial = result.documents
        let doc = partial[1]
        partial[1] = StatementDocument(
            source: doc.source, scope: doc.scope, lines: doc.lines, skipped: [.init(row: 3, reason: "交易时间无效")])
        let hold = try await f.ledger.previewReconciliation(partial)
        #expect(hold.removableFiles(result.files).isEmpty)

        let mail = try MailBillReader.extract(
            MailMessage(
                subject: "", sender: "", plainText: nil, html: nil,
                attachments: [.init(filename: "bill.zip", mediaType: "", data: data)]))
        #expect(mail.needsAttention && mail.parts[0].isLocked && !mail.canPostFiles)
        let opened = try await MailBillReader.unlock(mail, at: 0, password: "123456")
        #expect(opened.documents.count == 2 && !opened.needsAttention && !opened.canPostFiles)
    }
}
