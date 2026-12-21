import Foundation
import Testing

@testable import folio

struct MailMIMETests {
    @Test func decodesNestedBodiesAndKeepsAttachmentBytes() throws {
        let bill = Data("日期,金额\n2026-10-01,12.50".utf8)
        let source = """
            From: =?GBK?Q?=C0=EE=CB=C4?= <demo@example.invalid>
            Subject: =?UTF-8?B?\(Data("虚构".utf8).base64EncodedString())?=
              =?UTF-8?Q?=E8=B4=A6=E5=8D=95?=
            Content-Type: multipart/mixed; boundary="outer"

            --outer
            Content-Type: multipart/alternative; boundary=inner

            --inner
            Content-Type: text/plain; charset=gb2312
            Content-Transfer-Encoding: quoted-printable

            =BF=A7=
            =B7=C8
            --inner
            Content-Type: text/html; charset=utf-8

            <p>咖啡</p>
            --inner--
            --outer
            Content-Type: text/csv
            Content-Disposition: attachment;
              filename*=utf-8''..%2F%E8%B4%A6%E5%8D%95.csv
            Content-Transfer-Encoding: base64

            \(bill.base64EncodedString())
            --outer--
            """
        let message = try MailMIME.decode(Data(source.replacingOccurrences(of: "\n", with: "\r\n").utf8))
        #expect(message.sender == "李四 <demo@example.invalid>")
        #expect(message.subject == "虚构账单")
        #expect(message.plainText == "咖啡")
        #expect(message.html == "<p>咖啡</p>")
        #expect(message.attachments.count == 1)
        let attachment = try #require(message.attachments.first)
        #expect(attachment.filename == "账单.csv")
        #expect(attachment.mediaType == "text/csv")
        #expect(attachment.data == bill)
    }

    @Test func rejectsIncompleteOrAmbiguousMailWithoutReturningPartialResults() {
        let boundary = "Content-Type: multipart/mixed; boundary=x\n\n"
        for source in [
            boundary + "--x\nContent-Type: text/plain\n\n正文",
            boundary + String(repeating: "--x\nContent-Type: text/plain\n\n正文\n", count: 49) + "--x--",
            "Subject: 虚构\nContent-Transfer-Encoding: base64\n\nbm90#",
            "Subject: 虚构\nContent-Transfer-Encoding: quoted-printable\n\nabc=2",
            "Subject: 甲\nSubject: 乙\n\n正文",
        ] {
            #expect(throws: (any Error).self) { try MailMIME.decode(Data(source.utf8)) }
        }
    }
}
