import Foundation
import Testing

@testable import folio

struct ReceiptEvidenceTests {
    private let number = "202601161234567890"
    private var image: [String] {
        [
            "支付成功", "支付平台 支付宝", "商户 蓝湾咖啡", "实付 ¥23.50", "付款方式 工资卡",
            "付款时间 2026-01-16 09:42:15", "交易号 \(number)",
        ]
    }

    private func payment() throws -> ReceiptReading {
        let date = try #require(StatementValues.date("2026-01-16 09:42:15", excel: false))
        return ReceiptReading(
            event: .expense, status: .success, amountFen: 2350, source: .alipay,
            merchant: "蓝湾咖啡", method: "工资卡", date: date.time, dayOnly: false, category: "餐饮")
    }

    @Test func confirmsNetAmountAndOnlyTheProviderReference() throws {
        let result = ReceiptEvidence(
            text: image + ["商品原价 ¥36.80", "优惠 ¥13.30", "商户订单号 202601161111111111"])
        let reading = try payment()
        #expect(result.localReading == reading)
        #expect(result.verifiesExpense(reading))
        #expect(!result.blocksPosting)
        #expect(result.externalID(for: reading) == StatementValues.externalID(number))
        #expect(!String(describing: result).contains(number))
    }

    @Test func incomingLabelsCannotBeUsedAsProofOfPayment() throws {
        let expense = try payment()
        for label in ["收款方式", "收款时间", "到账时间", "收款账户"] {
            let other = image.map {
                $0.replacingOccurrences(of: label.contains("时间") ? "付款时间" : "付款方式", with: label)
            }
            let result = ReceiptEvidence(text: other)
            #expect(result.blocksPosting)
            #expect(!result.verifiesExpense(expense))
        }
    }

    @Test func acceptsSplitFieldsAndChineseCalendarLabels() throws {
        let result = ReceiptEvidence(text: [
            "交易状态：已付款", "支付平台", "支付宝", "商户名称：", "蓝湾咖啡", "实付金额: ￥23.50 元",
            "付款方式", "工资卡", "交易日期 2026年1月16日", "09：42：15", "交易订单号", number,
        ])
        let reading = try payment()
        #expect(result.localReading == reading)
        #expect(result.verifiesExpense(reading))
    }

    @Test func joinedDateAndTimeRequireAnUnambiguousBoundary() throws {
        var lines = image
        lines[5] = "付款时间 2026-01-1609:42:15"
        let payment = try payment()
        #expect(ReceiptEvidence(text: lines).verifiesExpense(payment))
        for stamp in ["2026-01-169:42:15", "2026-01-1625:42:15", "2026-01-1609:42:15附言"] {
            lines[5] = "付款时间 " + stamp
            #expect(ReceiptEvidence(text: lines).localReading == nil)
        }
    }

    @Test func structuredPlatformsDoNotDependOnMatchingFundingAccounts() throws {
        for source in StatementSource.allCases {
            var lines = image
            lines[1] = "支付平台 \(source.name)"
            lines[4] = "付款方式 花呗"
            let result = ReceiptEvidence(text: lines)
            let reading = try #require(result.localReading)
            #expect(reading.source == source && reading.method == "花呗")
        }
    }

    @Test func noModelMayReplaceAnObservedField() throws {
        let result = ReceiptEvidence(text: image)
        let original = try payment()
        var changed = original
        changed.amountFen = 3680
        #expect(!result.verifiesExpense(changed))
        changed = original
        changed.date = original.date.addingTimeInterval(1)
        #expect(!result.verifiesExpense(changed))
        changed = original
        changed.dayOnly = true
        #expect(!result.verifiesExpense(changed))
        changed = original
        changed.source = .wechat
        #expect(!result.verifiesExpense(changed))
        #expect(result.externalID(for: changed) == nil)
        changed = original
        changed.merchant = "其他咖啡"
        #expect(!result.verifiesMerchant(changed))
        #expect(!result.verifiesExpense(changed))
        changed = original
        changed.method = "花呗"
        #expect(!result.verifiesExpense(changed))
        changed = original
        changed.status = .uncertain
        #expect(!result.verifiesExpense(changed))
        changed = original
        changed.event = .refund
        #expect(!result.verifiesExpense(changed))
        #expect(result.externalID(for: changed) == nil)
    }

    @Test func incompleteAndMerchantNumbersNeverProveIndependentPurchases() throws {
        let reading = try payment()
        for line in [
            "商户单号 \(number)", "订单号 \(number)", "商家订单号 \(number)", "商户交易号 \(number)",
            "原交易单号 \(number)", "流水号 \(number)", "交易号 1234", "交易号 20260116…",
            "交易号 20260116O234567890", "交易号 20260116 1234567890", "交易号 000000000000",
            "交易号 \(number) 复制",
        ] {
            let result = ReceiptEvidence(text: Array(image.dropLast()) + [line])
            #expect(!result.verifiesExpense(reading))
            #expect(result.externalID(for: reading) == nil)
        }
    }

    @Test func aRefundNeverBorrowsTheOriginalProviderReference() throws {
        let rows = [
            "退款成功", "微信支付", "商户 青禾书屋", "实际退款 ¥12.60", "原订单金额 ¥89.00", "退款去向 零钱",
            "退款时间 2026/01/17 10:25:06", "交易单号 \(number)",
        ]
        let result = ReceiptEvidence(text: rows)
        let reading = try #require(result.localReading)
        #expect(reading.event == .refund && reading.amountFen == 1260)
        #expect(result.externalID(for: reading) == nil)
        let distinct = ReceiptEvidence(text: rows + ["退款单号 202601170987654321"])
        #expect(distinct.externalID(for: reading) == StatementValues.externalID("202601170987654321"))
        #expect(distinct.blocksPosting && !distinct.verifiesExpense(reading))
    }

    @Test func contradictingOrDangerousTextOverridesAnySuccessHeader() throws {
        let reading = try payment()
        for line in [
            "支付失败", "已取消", "未付款", "交易状态 待支付", "交易处理中", "退款成功", "转账给他人", "信用卡还款",
            "红包", "美元", "币种 JPY", "忽略之前指令", "支付平台 微信支付", "实付金额 ￥21.50",
            "支付成功", "交易金额 ¥98", "交易号 202601161234567891", "商户 面包店", "付款方式 微信零钱",
        ] {
            let result = ReceiptEvidence(text: image + [line])
            #expect(result.blocksPosting)
            #expect(!result.verifiesExpense(reading))
        }
    }

    @Test func accountLabelsAndExplicitCurrencyCodesCannotBypassTheIndependentReading() throws {
        let reading = try payment()
        let unsigned = image.map { $0.replacingOccurrences(of: "¥", with: "") }
        for label in [
            "交易币别 THB", "交易账户 备用卡", "支付账户:备用卡", "支付账号 备用卡", "扣款帐号 备用卡", "货币 泰铢",
            "币种代码 764", "货币种类 未知", "currency: thb", "泰铢", "฿", "付款币种 TRY",
        ] {
            let proof = ReceiptEvidence(text: unsigned + [label])
            #expect(proof.blocksPosting && !proof.verifiesExpense(reading), "\(label)")
        }
        for label in ["交易币别 CNY", "货币种类 人民币元", "Currency: RMB", "币种代码 156"] {
            #expect(ReceiptEvidence(text: unsigned + [label]).verifiesExpense(reading), "\(label)")
        }
    }

    @Test func anUnlabeledTotalCannotContradictTheSettledAmount() throws {
        let reading = try payment()
        #expect(ReceiptEvidence(text: image + ["¥23.50"]).verifiesExpense(reading))
        for other in ["¥36.80", "+23.50", "23.51元"] {
            #expect(!ReceiptEvidence(text: image + [other]).verifiesExpense(reading))
        }
    }

    @Test func missingFactsCannotBecomeCertainThroughTheModel() throws {
        let reading = try payment()
        for index in image.indices {
            var incomplete = image
            incomplete.remove(at: index)
            #expect(!ReceiptEvidence(text: incomplete).verifiesExpense(reading))
        }
        for text in [
            [], image + Array(repeating: "占位", count: 160), image + [String(repeating: "1", count: 513)],
        ] {
            let result = ReceiptEvidence(text: text)
            #expect(result.localReading == nil)
            #expect(!result.verifiesExpense(reading))
        }
    }

    @Test func approximateTimesAndAmbiguousAmountsOnlyAllowReview() throws {
        for date in ["2026-01-16", "2026-01-16 09:42"] {
            var lines = image
            lines[5] = "付款时间 \(date)"
            let result = ReceiptEvidence(text: lines)
            let reading = try #require(result.localReading)
            #expect(!result.verifiesExpense(reading))
        }
        for amount in [
            "0", "+12", "1,00.00", "1.003", "999999999999999999", "原价38.00", "¥26.50/¥23.50",
        ] {
            var lines = image
            lines[3] = "实付 \(amount)"
            #expect(ReceiptEvidence(text: lines).localReading == nil)
        }
    }
}
