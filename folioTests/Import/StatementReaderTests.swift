import Foundation
import Testing

@testable import folio

struct StatementReaderTests {
    @Test func aSplitClockIsKeptAndLongAccountNumbersAreMasked() throws {
        let doc = try parse(
            """
            交易日期,交易时间,交易对方,收支,金额,交易账户,交易状态,流水号
            2025-04-02,08:30:00,门店 18234567898,支出,16.8,卡 6222 9999 1234 5678,成功,010101
            2025-04-02,09:30:00,理财产品,收入,1000,卡 6222 9999 1234 5678,成功,010102
            """, as: .bank)
        let first = try #require(doc.lines.first)
        #expect(first.day == "2025-04-02" && !first.dateOnly)
        #expect(!first.method.contains("6222") && !first.merchant.contains("18234"))
        #expect(doc.lines.last?.reason == .transfer)
    }

    private func parse(_ text: String, as provider: StatementSource? = nil) throws -> StatementDocument {
        try StatementReader.decode(Data(text.utf8), format: "csv", preferredSource: provider)
    }

    private let alipay = "交易时间,交易分类,交易对方,对方账号,商品说明,收/支,金额,收/付款方式,交易状态,交易订单号,商家订单号,备注"
    private let wechat = "交易时间,交易类型,交易对方,商品,收/支,金额(元),支付方式,当前状态,交易单号,商户单号,备注"

    @Test func genericExportsUseStatementTitlesAndRejectContradictorySources() throws {
        let header = "交易时间,商户,收支,金额,支付方式,交易状态,流水号"
        let row = "2025-01-02 08:00:10,云朵咖啡,支出,16.80,工资卡,交易成功,A01"
        for provider in StatementSource.allCases {
            let title = provider.name + "交易明细"
            #expect(try parse("\(title)\n\(header)\n\(row)").source == provider)
        }
        #expect(throws: ImportError.source) { try parse("支付宝交易明细\n\(wechat)\n\(row)") }
    }

    @Test func alipayPreambleIsNotAnEntryOrAnIdentity() throws {
        let data = """
            支付宝交易记录明细查询
            支付宝账号：fiction@example.invalid
            -----------------------------------
            \(alipay),
            2025-04-01 08:25:01,餐饮美食,瑞幸咖啡,16812345678,"燕麦,拿铁",支出,16.80,招商银行(1234),交易成功,00001234567890123456789\t,998812,忽略,
            2025-04-01 08:31:01,交通出行,地铁公司,,地铁,支出,3,花呗,付款成功,abc1234,,,
            2025-04-01 18:31:01,工资理财,工资代发,,,收入,"1,280.35",余额,收款成功,zq23123,,,
            """
        let result = try parse(data)
        #expect(result.source == .alipay)
        #expect(result.lines.count == 3 && result.skipped.isEmpty)
        let coffee = try #require(result.lines.first)
        #expect(coffee.row == 5 && coffee.amountFen == 1680)
        #expect(coffee.merchant == "瑞幸咖啡" && coffee.category == "餐饮")
        #expect(coffee.method == "招商银行(1234)" && coffee.kind == .payment)
        #expect(coffee.externalID?.count == 64)
        #expect(!String(describing: result).contains("16812345678"))
        #expect(!String(describing: result).contains("fiction@"))
        #expect(!String(describing: result).contains("00001234567890123456789"))
        #expect(result.lines.last?.amountFen == 128035 && result.lines.last?.kind == .credit)
        let reordered = try parse("\n\n" + data)
        #expect(result.lines.map(\.id) == reordered.lines.map(\.id))
    }

    @Test func wechatStatusAndSpecialFlowsStayDistinct() throws {
        let document = try parse(
            """
            微信支付账单明细
            \(wechat)
            2025/4/2 8:20:05,商户消费,美味餐厅,套餐,支出,¥18.6,零钱,支付成功,012344,/,
            2025/4/2 9:12:00,转账,小周,/,支出,￥500.00,零钱,对方已收钱,0222,/,
            2025/4/2 9:32:00,商户消费,商店,/,支出,45,零钱,已全额退款,0333,/,
            2025/4/2 9:33:00,退款,商店,/,收入,45,零钱,退款成功,0333,/,
            2025/4/2 9:42:00,信用卡还款,银行,/,不计收支,80,零钱,支付成功,0444,/,
            2025/4/2 9:43:00,商户消费,商店,/,支出,0.01,零钱,支付失败,0555,/,
            2025/4/2 9:44:00,商户消费,商店,/,支出,19.8,零钱,状态不明,0666,/,
            """)
        #expect(document.source == .wechat)
        #expect(document.lines.map(\.kind) == [.payment, .transfer, .payment, .refund, .repayment, .payment])
        #expect(document.lines.first?.amountFen == 1860 && document.lines.first?.reason == nil)
        #expect(document.lines[2].reason == .refundNotice)
        #expect(document.lines[3].id != document.lines[2].id)
        #expect(document.lines.last?.reason == .unclearStatus)
        #expect(document.skipped.map(\.row) == [8])
    }

    @Test func unsettledRowsLeaveTheOrderAvailableForTheFinalStatement() throws {
        let document = try parse(
            """
            交易时间,交易类型,商户,商品名称,收支,金额,交易状态,流水号
            2025-04-01 09:00:00,预授权,酒店,,支出,100,成功,A01
            2025-04-01 09:01:00,押金冻结,酒店,,支出,100,,A01
            2025-04-01 09:02:00,消费,酒店,,支出,100,处理中,A01
            2025-04-01 09:03:00,消费,酒店,,支出,100,待入账,A01
            2025-04-01 09:04:00,消费撤销,酒店,,收入,100,交易成功,A01
            2025-04-01 09:05:00,消费,酒店,免押金客房,支出,100,已入账,A01
            2025-04-01 09:06:00,退款,酒店,,收入,20,退款申请中,R01
            2025-04-01 09:07:00,退款,酒店,,收入,20,退款失败,R01
            2025-04-01 09:08:00,退款,酒店,,收入,20,退款成功,R01
            """)
        #expect(document.skipped.map(\.row) == [2, 3, 4, 5, 6, 8, 9])
        #expect(document.requiresManualReview)
        #expect(document.lines.map(\.kind) == [.debit, .refund])
        #expect(document.lines.first?.reason == nil && document.lines.last?.reason == .refund)
        #expect(document.lines.compactMap(\.externalID).count == 2)
    }

    @Test func bankAndUnionPayUseSignedOrSeparateAmounts() throws {
        let bank = try parse(
            """
            交易日期,记账日期,摘要,交易场所,交易金额(收入),交易金额(支出),流水号
            20250401,20250401,消费,便利店,,18.90,0068
            2025-04-01,2025-04-01,工资,单位,"3,000.00",0,0069
            2025-04-01,2025-04-01,错行,商店,100,30,0070
            """, as: .bank)
        #expect(bank.lines.map(\.kind) == [.debit, .credit] && bank.lines.allSatisfy(\.dateOnly))
        #expect(bank.skipped.count == 1 && bank.lines.first?.merchant == "便利店")
        let card = try parse(
            """
            交易时间,商户名称,交易金额,交易状态,交易流水号
            2025-04-02 18:11:01,便利店,-30.00,交易成功,0123456
            2025-04-02 19:11:01,返现,+5.50,交易成功,0123457
            """, as: .unionPay)
        #expect(card.source == .unionPay)
        #expect(card.lines.map(\.kind) == [.payment, .credit])
        #expect(card.lines.map(\.amountFen) == [3000, 550])
    }

    @Test func foreignCurrencyIsNeverSilentlyRecordedAsYuan() throws {
        let bank = try parse(
            """
            交易时间,摘要,收支,金额,币种,交易账户,流水号
            2025-04-02 10:00:00,早餐,支出,12.30,人民币,工资卡,C01
            2025-04-02 10:01:00,午餐,支出,22.50, cny ,工资卡,C02
            2025-04-02 10:02:00,海外商户,支出,50.00,USD,工资卡,C03
            2025-04-02 10:03:00,转入,收入,10.00,港币,工资卡,C04
            2025-04-02 10:04:00,商户,支出,20.00,,工资卡,C05
            """, as: .bank)
        #expect(bank.lines.map(\.amountFen) == [1230, 2250])
        #expect(bank.skipped.map(\.row) == [4, 5, 6])
        #expect(bank.skipped.allSatisfy { $0.reason.contains("币种") })
    }

    @Test func splitAmountsCannotOverrideConflictingTotalsOrDirections() throws {
        let bank = try parse(
            """
            交易时间,摘要,收支,借贷标志,交易金额,借方发生额,贷方发生额,交易账户,流水号
            2025-04-02 10:00:00,早餐,支出,借,-16.80,16.80,,工资卡,M01
            2025-04-02 10:01:00,午餐,收入,贷,+20.00,20.00,,工资卡,M02
            2025-04-02 10:02:00,晚餐,支出,借,28.90,8.90,,工资卡,M03
            2025-04-02 10:03:00,商店,收入,借,10.00,,,工资卡,M04
            2025-04-02 10:04:00,奖金,收入,贷,+45.00,,45.00,工资卡,M05
            2025-04-02 10:05:00,中性,不计收支,,,20.00,,工资卡,M06
            """, as: .bank)
        #expect(bank.lines.map(\.amountFen) == [1680, 4500, 2000])
        #expect(bank.skipped.map(\.row) == [3, 4, 5])
        #expect(bank.lines.last?.reason == .unclearFlow)
    }

    @Test func inputValidationNeverRoundsOrTruncates() throws {
        let doc = try parse(
            """
            \(alipay)
            2025-02-29 09:00:00,餐饮,商店,,,支出,2.22,零钱,支付成功,123,,
            2025-01-01 09:00:00,餐饮,商店,,,支出,2.225,零钱,支付成功,124,,
            2025-01-01 09:00:00,餐饮,商店,,,支出,0,零钱,支付成功,125,,
            2025-01-01 09:00:00,餐饮,商店,,,支出,99999999999999999999,零钱,支付成功,126,,
            2025-01-01 09:00:00,餐饮,商店,,,支出,2.22,零钱,支付成功,3.14159E+22,商家单号,
            2025-01-01 09:00:00,餐饮,商店,,,支出,2.22,零钱,支付成功,,商家单号,
            """)
        #expect(doc.skipped.count == 4)
        #expect(doc.lines.count == 2 && doc.lines.allSatisfy { $0.externalID == nil })
        #expect(Set(doc.lines.map(\.id)).count == 2)
        #expect(throws: (any Error).self) { try parse("日期,金额\n2025-04-03,3000") }
        #expect(throws: (any Error).self) { try parse("\(alipay)\n") }
        #expect(throws: (any Error).self) { try parse("\(wechat)\n", as: .alipay) }
        #expect(throws: (any Error).self) { try StatementReader.decode(Data(), format: "zip") }
    }
}
