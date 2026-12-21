import Foundation
import Testing

@testable import folio

@MainActor
struct InboxAgendaTests {
    @Test func previewsAndRepeatedCopiesAreNotAdditionalTransactions() throws {
        let batch = UUID()
        func file(_ index: Int, _ kind: ShareFile.Kind) -> ShareFile {
            ShareFile(
                batch: batch, index: index, digest: StatementValues.digest(["\(index)"]), kind: kind,
                received: .now, size: 100)
        }
        let groups = SharedBatch.group([file(0, .image), file(1, .image), file(2, .csv)])
        let image = try #require(groups.first { $0.photos })
        let statement = try #require(groups.first { !$0.photos })
        let summaries: [String: InboxSummary] = [
            image.id: .init(source: nil, proposed: 1, pending: 1, linked: 0, duplicates: 0, unread: 0),
            statement.id: .init(source: nil, proposed: 0, pending: 0, linked: 0, duplicates: 7, unread: 0),
        ]
        let agenda = InboxAgenda(pending: [], batches: groups, summaries: summaries, mail: 2, notices: 1)
        #expect(agenda.shared.count == 1 && agenda.cleanup.count == 1)
        #expect(agenda.count == 4 && agenda.count(for: .incoming) == 4)
        let warning = InboxAgenda(pending: [], warnings: true)
        #expect(warning.hasAttention && warning.count == 0)
    }

    @Test func aBankOrderCoversItsPairedNoticeButNotAnUnrelatedPayment() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.ledger.save { store in
            _ = try await store.addAccount(
                name: "招行 1234", kind: .bank, openingFen: 50_000, date: CreditCycle.date("2025-01-01"))
        }
        let stamp = "2025-01-07 10:00:00"
        let before = try f.data
        let bill = f.bill("BANK-001", "16.80", at: stamp, account: "招行 1234", merchant: "支付宝-云朵咖啡")
        let review = try await f.preview([bill], source: .bank, options: .init(reviewAll: true))
        try await f.ledger.commitImport(review)
        let data = try f.data
        #expect(data.imports.pending.count == 1 && data.cashFen == before.cashFen)
        let wallet = "支付成功，金额：16.80元，商户：云朵咖啡，支付方式：招行储蓄卡(1234)，交易时间：\(stamp)，交易单号：PAY-001"
        let bank = "您尾号1234的储蓄卡于\(stamp)通过支付宝消费人民币16.80元，商户：云朵咖啡，银行流水号：BANK-001"
        func rows(_ text: String) async throws -> [PaymentNoticeInbox.Row] {
            let items = try [(PaymentNoticeOrigin.alipay, wallet), (.cmb, text)].map { origin, body in
                let notice = try #require(
                    PaymentNoticeReader.read(
                        app: origin.rawValue, title: "交易提醒", body: body, receivedAt: .now))
                return PaymentNoticeJournal.Item(id: UUID(), origin: origin, notice: notice)
            }
            return try await PaymentNoticeInbox.preview(items, snapshot: data)
        }
        let matched = try await rows(bank)
        #expect(matched.count == 1 && matched[0].inStatementReview && !matched[0].needsReview)
        let other = try await rows(bank.replacingOccurrences(of: "BANK-001", with: "BANK-002"))
        #expect(other.count == 1 && other[0].needsReview)
        #expect(try f.data.revision == data.revision)
    }
}
