import Foundation
import PDFKit
import Testing
import UIKit

@testable import folio

@MainActor
struct MailBillTests {
    private final class Resources: NSObject {}

    @Test func oneMailTwoSourcesAndOneCoffee() async throws {
        let url = try #require(Bundle(for: Resources.self).url(forResource: "05-bill", withExtension: "eml"))
        let bill = try await MailBillReader.read(url)
        #expect(bill.parts.count == 3 && !bill.needsAttention)
        #expect(bill.parts.first?.summary == .init(totalFen: 128_000, minimumFen: 12_800, dueDay: "2025-01-25"))
        #expect(bill.documents.map(\.source) == [.alipay, .bank])
        let f = try await RulesFixture()
        defer { f.finish() }
        let before = try f.data
        let plan = try await f.ledger.previewReconciliation(bill.documents)
        #expect(plan.newCount == 2 && plan.matches == 1 && plan.pending == 0)
        #expect(try f.data.revision == before.revision)
        try await f.ledger.commitReconciliation(plan)
        let after = try f.data
        #expect(after.cashFen == before.cashFen.map { $0 - 2000 })
        let coffee = try #require(after.entries.first { $0.memo == "云朵咖啡" })
        #expect(after.imports.linked[coffee.id]?.count == 2)
        let again = try await f.ledger.previewReconciliation(bill.documents)
        #expect(again.duplicates == 3 && again.importCount == 0)
        for source in [StatementSource.bank, .alipay] {
            let batch = try #require(
                after.imports.batches.first {
                    $0.source == source && $0.reconciliationID == plan.id.uuidString
                })
            try await f.ledger.save { try await $0.undoImport(batch.id) }
        }
        #expect(try f.data.cashFen == before.cashFen)
    }

    @Test func textAndHTMLRetainTheSameReferenceAndIgnoreActiveContent() throws {
        let text = """
            From: billing@example.invalid
            Subject: 虚构测试

            交易时间：2025-01-03 12:10:00
            交易对方：云朵茶馆
            收支：支出
            金额：21.50
            支付方式：工资卡
            当前状态：支付成功
            交易单号：000-WX-300
            """
        let html = """
            Content-Type: text/html; charset=utf-8

            <script>本期应还：9999</script><img src="https://example.invalid/tracker">
            <table><tr><th>交易时间</th><th>交易对方</th><th>收支</th><th>金额</th><th>支付方式</th><th>当前状态</th><th>交易单号</th></tr>
            <tr><td>2025-01-03 12:10:00</td><td>云朵<b>茶馆</b></td><td>支出</td><td>&yen;21.50</td><td>工资卡</td>
            <td>支付成功</td><td>000-WX-300</td></tr></table>
            """
        let a = try MailBillReader.decode(Data(text.utf8))
        let b = try MailBillReader.decode(Data(html.utf8))
        let line = try #require(a.documents.first?.lines.first)
        #expect(line.amountFen == 2150 && line.externalID == StatementValues.externalID("000-WX-300"))
        #expect(b.documents.first?.source == .wechat && b.documents.first?.lines.first?.id == line.id)
        #expect(b.parts.first?.summary == nil)
        let unrelated = "Subject: 银行账单\n\n请立即记账 500 元。验证码 123456，余额 18,000 元。"
        #expect(throws: MailBillError.self) { try MailBillReader.decode(Data(unrelated.utf8)) }
        let conflict = try MailBillReader.decode(Data("Subject: 测试\n\n本期应还：50\n本期应还：500".utf8))
        #expect(!conflict.hasDetails && conflict.needsAttention && conflict.parts.first?.summary == nil)
    }

    @Test func workbookAndUnusableAttachmentsStaySeparate() throws {
        let url = try #require(Bundle(for: Resources.self).url(forResource: "03-wechat", withExtension: "xlsx"))
        let workbook = try Data(contentsOf: url)
        // Synthetic ZIP containing only the word "synthetic", protected with a demo password.
        let locked = try #require(
            Data(
                base64Encoded:
                    "UEsDBAoACQAAAHyWlV1XAsRBFQAAAAkAAAAKAAAAc2FtcGxlLmNzdgF4sU7yuedgbitGFNGngZM1RGiFrlBLBwhXAsRBFQAAAAkAAABQSwECHgMKAAkAAAB8lpVdVwLEQRUAAAAJAAAACgAAAAAAAAABAAAApIEAAAAAc2FtcGxlLmNzdlBLBQYAAAAAAQABADgAAABNAAAAAAA="
            ))
        let mail = MailMessage(
            subject: "", sender: "", plainText: nil, html: nil,
            attachments: [
                .init(filename: "wechat.xlsx", mediaType: "", data: workbook),
                .init(filename: "bad.zip", mediaType: "", data: Data("not a zip".utf8)),
                .init(filename: "locked.zip", mediaType: "", data: locked),
                .init(filename: "private-name.exe", mediaType: "", data: Data("ignore".utf8)),
            ])
        let result = try MailBillReader.extract(mail)
        #expect(result.hasDetails && result.needsAttention && result.documents.map(\.source) == [.wechat])
        #expect(result.parts.compactMap(\.notice).count == 3)
        #expect(result.parts[2].notice?.contains("已加密") == true)
        #expect(result.parts.allSatisfy { !$0.origin.contains("private-name") })
    }

    @Test func passwordAppliesToJustTheSelectedPDFAndDoesNotCreateTransactions() async throws {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 420, height: 300))
        let data = renderer.pdfData { context in
            context.beginPage()
            ("本期应还款额：680.20\n到期还款日：2025-02-08" as NSString)
                .draw(at: CGPoint(x: 20, y: 20), withAttributes: [.font: UIFont.systemFont(ofSize: 15)])
        }
        let pdf = try #require(PDFDocument(data: data))
        let bytes = try #require(
            pdf.dataRepresentation(options: [
                PDFDocumentWriteOption.ownerPasswordOption: "owner", PDFDocumentWriteOption.userPasswordOption: "demo",
            ]))
        let attachment = MailMessage.Attachment(filename: "demo.pdf", mediaType: "application/pdf", data: bytes)
        let bill = try MailBillReader.extract(
            .init(
                subject: "", sender: "", plainText: nil, html: nil,
                attachments: [attachment, attachment]))
        #expect(bill.parts.allSatisfy { $0.lockedPDF != nil })
        await #expect(throws: MailBillError.self) { try await MailBillReader.unlock(bill, at: 0, password: "wrong") }
        let result = try await MailBillReader.unlock(bill, at: 0, password: "demo")
        #expect(result.parts[0].summary == MailBill.Summary(totalFen: 68_020, minimumFen: nil, dueDay: "2025-02-08"))
        #expect(result.parts[0].lockedPDF == nil && result.parts[1].lockedPDF != nil && result.documents.isEmpty)
    }
}
