import Foundation
import Testing

@testable import folio

struct PaymentNoticeTests {
    @Test func keepOnlyStructuredPaymentEvidence() throws {
        let time = try #require(StatementValues.date("2025-01-07 12:00:00", excel: false)?.time)
        let received = time.addingTimeInterval(72)
        let bank = try #require(
            PaymentNoticeReader.read(
                app: "招商银行", title: "账户变动通知",
                body: "您尾号1234的储蓄卡于2025-01-07 12:00:00通过支付宝消费人民币16.80元，商户：云朵咖啡，余额9,876.54元，银行流水号：BANK-7788",
                receivedAt: received))
        #expect(bank.source == .bank && bank.channel == .alipay && bank.event == .expense)
        #expect(bank.amountFen == 1680 && bank.occurredAt == time && bank.receivedAt == received)
        #expect(bank.merchant == "云朵咖啡" && bank.category == "餐饮")
        #expect(bank.funding == .card(issuer: "招商银行", tail: "1234", kind: .bank))
        #expect(bank.externalID == StatementValues.externalID("BANK-7788"))
        let rendered = String(reflecting: bank)
        #expect(!rendered.contains("BANK-7788") && !rendered.contains("9,876") && !rendered.contains("您尾号"))
        let partial = try #require(
            PaymentNoticeReader.read(
                app: "中国工商银行", title: "交易提醒",
                body: "您尾号0456的借记卡于01月07日 12:00发生快捷支付人民币8元，交易商户：财付通-云朵超市",
                receivedAt: received))
        #expect(partial.channel == .wechat && partial.merchant == "云朵超市" && partial.occurredAt == nil)
        let unnamed = try #require(
            PaymentNoticeReader.read(
                app: "支付宝", title: "支付成功", body: "金额：16.80元，付款方式：银行卡尾号1234", receivedAt: received))
        #expect(unnamed.funding == nil)

        let wallet = try #require(
            PaymentNoticeReader.read(
                app: "支付宝", title: "支付成功", body: "你已向云朵咖啡付款16.80元，付款方式：花呗", receivedAt: received))
        #expect(wallet.funding == .huabei && wallet.externalID == nil && wallet.occurredAt == nil)
        #expect(wallet.amountFen == 1680 && wallet.event == .expense && wallet.merchant == nil)
        let refund = try #require(
            PaymentNoticeReader.read(
                app: "支付宝", title: "退款成功", body: "退款金额：8元，退款时间：2025-01-07 12:00:00", receivedAt: received))
        #expect(refund.event == .refund && refund.occurredAt == time)
        let wechat = try #require(
            PaymentNoticeReader.read(
                app: "微信", title: "微信支付", subtitle: "支付成功",
                body: "付款金额：￥12.50\n商户：云朵小铺\n支付方式：零钱\n交易单号：WX-001", receivedAt: received))
        #expect(wechat.source == .wechat && wechat.funding == .wechatBalance && wechat.amountFen == 1250)
        let union = try #require(
            PaymentNoticeReader.read(
                app: "云闪付", title: "消费提醒",
                body: "消费成功，金额：人民币1,234.56元，商户：云朵超市，支付方式：建行信用卡（0068）", receivedAt: received))
        #expect(union.amountFen == 123456 && union.source == .unionPay && union.category == "购物")
        #expect(union.funding == .card(issuer: "建设银行", tail: "0068", kind: .creditCard))
    }

    @Test func rejectNonPaymentMessagesAndUnsafeFields() {
        let valid = "支付成功，付款金额：¥16.80，商户：云朵咖啡，支付方式：零钱"
        let rejects = [
            ("其他App", "微信支付", valid),
            ("微信", "聊天群", valid),
            ("微信", "微信支付", "朋友：\(valid)"),
            ("微信", "微信支付", "你收到一条消息"),
            ("微信", "微信支付", valid + "，备注：周末晚餐"),
            ("微信", "微信支付", valid + "，验证码：123456"),
            ("微信", "微信支付", "付款成功，金额：8元，商户：138·0000·0000店，付款方式：零钱"),
            ("支付宝", "花呗还款提醒", "扣款成功，金额：320元，付款方式：招商银行储蓄卡(1234)"),
            ("支付宝", "退款成功", "退款金额：8元，付款时间：2025-01-01 10:00:00，退款单号：RF-001"),
            ("支付宝", "支付成功", "验证码 123456，请勿向他人透露"),
            ("支付宝", "支付成功", "付款金额：0元"),
            ("支付宝", "支付成功", "付款金额：1.001元"),
            ("支付宝", "支付成功", "金额：12.50美元"),
            ("支付宝", "支付成功", "付款金额：1元，支付金额：2元"),
            ("支付宝", "支付成功", "付款金额：8元，支付方式：银行卡，付款方式：花呗"),
            ("支付宝", "支付成功", "付款金额：8元，交易号：1234，交易单号：2025010712345678"),
            ("支付宝", "支付成功", "付款金额：8元，商户：电话13800000000"),
            ("支付宝", "支付成功", "付款金额：8元，商户：登录验证码"),
            ("支付宝", "支付成功", "付款金额：8元，商户：订单\u{200B}助手"),
            ("支付宝", "支付成功", "付款金额：8元，商户：https://example.invalid"),
            ("支付宝", "支付成功", "付款金额：8元，支付方式：建设银行6222000000001234"),
            ("支付宝", "支付成功", "付款金额：8元，商户：" + String(repeating: "甲", count: 800)),
            ("云闪付", "交易失败", "支付成功，金额：16.80元"),
            ("云闪付", "优惠通知", "消费满100元减20元"),
            ("云闪付", "消费提醒", "消费已撤销，金额：8元"),
            ("云闪付", "消费提醒", "消费成功，金额：8元，交易时间：2025-02-30 01:02"),
            ("工商银行", "交易提醒", "您尾号1234的储蓄卡预授权人民币10元"),
            ("招商银行", "交易提醒", "消费成功，金额：8元，交易账户：建行储蓄卡(1234)"),
        ]
        for (app, title, body) in rejects {
            let result = PaymentNoticeReader.read(app: app, title: title, body: body, receivedAt: .now)
            #expect(result == nil)
        }
        #expect(
            PaymentNoticeReader.read(
                app: "微信", title: "微信支付", subtitle: "朋友群", body: valid, receivedAt: .now) == nil)
    }
}
