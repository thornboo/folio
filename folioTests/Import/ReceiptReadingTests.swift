import Foundation
import Testing

@testable import folio

struct ReceiptReadingTests {
    private let payment = """
        {"event":"expense","status":"success","amount_fen":2830,"currency":"CNY","platform":"alipay",\
        "merchant":"蓝湾咖啡","method":"花呗","date":"2026-01-16","time":"09:42:15","category":"餐饮"}
        """

    @Test func modelOnlyReturnsAnObservation() throws {
        let row = try ReceiptReading.decode(payment)
        #expect(row.kind == .payment)
        #expect(row.amountFen == 2830)
        #expect(row.day == "2026-01-16")
        #expect(!row.dayOnly)
        #expect(row.merchant == "蓝湾咖啡" && row.method == "花呗")
        #expect(row.category == "餐饮")

        let refund = """
            {"event":"refund","status":"success","amount_fen":1,"currency":"CNY","platform":"wechat",\
            "merchant":"青禾书屋 13812345678","method":null,"date":"2026-01-16","time":null,"category":null}
            """
        let credit = try ReceiptReading.decode(refund)
        #expect(credit.kind == .refund && credit.dayOnly && credit.amountFen == 1)
        #expect(!credit.merchant.contains("13812345678"))
        #expect(credit.method.isEmpty && credit.category == nil)
        let bank = try ReceiptReading.decode(payment.replacingOccurrences(of: "alipay", with: "bank"))
        #expect(bank.kind == .debit)
    }

    @Test func rejectsAmbiguousMoneyUntrustedFieldsAndBadDates() {
        let substitutions = [
            ("2830", "true"), ("2830", "-1"), ("2830", "0"), ("2830", "2830.6"), ("2830", "\"2830\""),
            ("2830", "9999999999999999999999"), ("2830", "1e3"), ("CNY", "USD"),
            ("alipay", "unknown"), ("expense", "post"), ("success", "failed"),
            ("餐饮", "工资"), ("餐饮", "添加分类"), ("蓝湾咖啡", "蓝湾\\n咖啡"),
            ("2026-01-16", "2026-02-29"), ("09:42:15", "24:00:00"), ("09:42:15", "9:4"),
            ("{", "{\"accountID\":\"my-card\","), ("{", "{\"autoPost\":true,"), ("{", "{\"reference\":\"098765\","),
            ("{", "{\"tool_calls\":[],"),
        ]
        for (from, to) in substitutions {
            #expect(throws: RemoteModelError.invalidReply) {
                try ReceiptReading.decode(payment.replacingOccurrences(of: from, with: to))
            }
        }
        for invalid in ["{}", "[]", "ok", String(repeating: " ", count: 4097) + payment] {
            #expect(throws: RemoteModelError.invalidReply) { try ReceiptReading.decode(invalid) }
        }
    }
}
