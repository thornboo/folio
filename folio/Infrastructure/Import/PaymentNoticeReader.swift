import Foundation

/// Bounded, local templates for simulated notifications. The caller passes
/// individual fields, never a stored payload or an instruction to post.
enum PaymentNoticeReader {
    static func read(
        app: String, title: String, subtitle: String = "", body: String, receivedAt: Date
    ) -> PaymentNotice? {
        guard app.utf8.count <= 80, title.utf8.count <= 128, subtitle.utf8.count <= 128,
            (1...2048).contains(body.utf8.count), (0...253_402_300_799).contains(receivedAt.timeIntervalSince1970)
        else { return nil }
        let bank = NoticeFunding.issuer(app)
        let source: StatementSource
        switch app {
        case "支付宝": source = .alipay
        case "微信", "微信支付":
            guard title == "微信支付" || title == "微信支付凭证" else { return nil }
            source = .wechat
        case "云闪付", "银联云闪付": source = .unionPay
        default:
            guard bank != nil else { return nil }
            source = .bank
        }

        // Accept complete templates only. Never search arbitrary messages for a
        // price. This also rejects redacted previews, instructions and unknown fields.
        guard
            !body.contains(
                /验证码|校验码|动态码|口令|密码|登录|授权|短信码|勿泄露|拒绝|冻结|冲正|失败|取消|撤销|未成功|未支付|待支付|处理中|已关闭|营销|优惠券|红包|点击|https?|[…@]/),
            !body.contains(/(?i)USD|EUR|HKD|JPY|美元|港元|港币|欧元|日元|外币|汇率|[$€£]/)
        else { return nil }
        var fields = Fields(source: source, bank: bank)
        let headings: Set<String> =
            switch source {
            case .wechat: ["微信支付", "微信支付凭证"]
            case .alipay: ["支付宝", "支付通知", "交易提醒", "支付提醒", "花呗还款提醒"]
            case .unionPay: ["云闪付", "交易提醒", "消费提醒", "支付通知"]
            case .bank: [app, "交易提醒", "消费提醒", "账户变动通知", "账户变动提醒", "动账通知", "信用卡消费提醒"]
            }
        guard headings.contains(title) || fields.setEvent(title),
            subtitle.isEmpty || fields.setEvent(subtitle)
        else { return nil }

        let fragments = body.replacingOccurrences(of: "：", with: ":")
            .split { $0.isNewline || "，；;。".contains($0) }
        guard (1...12).contains(fragments.count) else { return nil }
        for (i, fragment) in fragments.enumerated() {
            let value = fragment.trimmingCharacters(in: .whitespaces)
            guard fields.consume(value, first: i == 0) else { return nil }
        }
        guard let event = fields.event, let amount = fields.amount else { return nil }
        if title == "花呗还款提醒", event != .repayment { return nil }
        if source == .bank, fields.funding == nil { return nil }
        if source == .wechat, fields.funding == nil && fields.externalID == nil { return nil }
        return PaymentNotice(
            source: source, channel: fields.channel, event: event, amountFen: amount, merchant: fields.merchant,
            funding: fields.funding, occurredAt: fields.occurredAt, receivedAt: receivedAt,
            externalID: fields.externalID)
    }

    private struct Fields {
        let source: StatementSource
        let bank: String?
        var channel: StatementSource?
        var event: ReceiptEvent?
        var amount: Int64?
        var merchant: String?
        var funding: NoticeFunding?
        var occurredAt: Date?
        var externalID: String?
        var sawBalance = false
        var sawMerchant = false
        var sawFunding = false
        var sawReference = false

        mutating func setEvent(_ label: String) -> Bool {
            let value: ReceiptEvent
            switch label {
            case "支付成功", "付款成功", "扣款成功", "消费成功", "已付款": value = .expense
            case "退款成功", "退款到账": value = .refund
            case "还款成功", "花呗还款成功", "信用卡还款成功": value = .repayment
            case "转账成功", "转出成功", "转入成功": value = .transfer
            case "收款成功", "收入到账": value = .income
            default: return false
            }
            guard event == nil || event == value else { return false }
            event = value
            return true
        }

        mutating func consume(_ text: String, first: Bool) -> Bool {
            if first {
                if setEvent(text) { return true }
                if source == .bank, text.hasPrefix("您尾号") { return bankDebit(text) }
                // “向…付款” can name a person. Keep only the amount unless
                // there is a separate, explicitly labelled merchant field.
                if source == .alipay, let match = text.wholeMatch(of: /[你您]已向[一-龥A-Za-z ·]{2,40}付款(.+)/) {
                    return setEvent("付款成功") && setAmount(String(match.1))
                }
                if let match = text.wholeMatch(of: /(支付成功|消费成功|付款成功|退款成功|还款成功|收款成功)[: ]?(.+)/) {
                    return setEvent(String(match.1)) && setAmount(String(match.2))
                }
            }
            if source == .bank, let balance = text.wholeMatch(of: /(?:可用)?余额:?(.+)/) {
                guard !sawBalance, Self.yuan(String(balance.1)) != nil else { return false }
                sawBalance = true
                return true
            }
            guard let split = text.firstIndex(of: ":") else { return false }
            let key = text[..<split].trimmingCharacters(in: .whitespaces)
            let value = text[text.index(after: split)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "金额", "交易金额": return setAmount(value)
            case "实付金额", "支付金额", "消费金额", "付款金额", "扣款金额":
                return event == .expense && setAmount(value)
            case "退款金额": return event == .refund && setAmount(value)
            case "还款金额": return event == .repayment && setAmount(value)
            case "转账金额": return event == .transfer && setAmount(value)
            case "收款金额": return event == .income && setAmount(value)
            case "商户", "商户名称", "交易商户", "收款商户", "商家": return setMerchant(value)
            case "支付方式", "付款方式", "扣款账户", "交易账户", "付款账户": return setFunding(value)
            case "交易时间": return setTime(value)
            case "付款时间", "支付时间", "扣款时间": return event == .expense && setTime(value)
            case "退款时间": return event == .refund && setTime(value)
            case "到账时间": return (event == .income || event == .refund) && setTime(value)
            case "还款时间": return event == .repayment && setTime(value)
            case "转账时间": return event == .transfer && setTime(value)
            case "交易号", "交易单号", "交易订单号", "交易流水号", "银行流水号", "退款单号":
                guard !sawReference, (event == .refund) == (key == "退款单号"),
                    key != "银行流水号" || source == .bank,
                    value.wholeMatch(of: /[A-Za-z0-9_*-]{1,80}/) != nil
                else { return false }
                sawReference = true
                // Short suffixes, placeholder dashes and masked numbers are
                // not stable identities. Keep the payment for manual review.
                if value.wholeMatch(of: /[0-9]{12,40}/) != nil
                    || (value.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_-]{5,79}/) != nil
                        && value.contains(/[0-9]/) && value.contains(/[A-Za-z]/) && !value.contains(/(?i)xxx/))
                {
                    externalID = StatementValues.externalID(value)
                }
                return true
            default: return false
            }
        }

        mutating func bankDebit(_ text: String) -> Bool {
            let debit =
                #/
                您尾号([0-9]{4})的?(储蓄卡|借记卡|信用卡|贷记卡|银行卡)?
                (?:于([0-9]{4}-[0-9]{2}-[0-9]{2}\s[0-9]{2}:[0-9]{2}(?::[0-9]{2})?
                    | [0-9]{1,2}月[0-9]{1,2}日\s?[0-9]{2}:[0-9]{2}(?::[0-9]{2})?))?
                (?:通过(支付宝|微信支付|财付通|云闪付))?(?:消费|扣款|支出|发生快捷支付)(.+)
                /#
            guard let match = text.wholeMatch(of: debit),
                setEvent("消费成功"), setFunding(String(match.2 ?? "") + String(match.1)),
                setAmount(String(match.5))
            else { return false }
            // Some bank alerts omit the year. Don't infer it from delivery.
            if let stamp = match.3, !stamp.contains("月"), !setTime(String(stamp)) { return false }
            if let route = match.4 { channel = StatementSource.bankCounterparty(String(route)).channel }
            return true
        }

        private static func yuan(_ text: String) -> Int64? {
            guard
                let match = text.wholeMatch(
                    of: /(?:(人民币|CNY|RMB|¥|￥) *)?([0-9][0-9,]*(?:\.[0-9]{1,2})?)(元)?/),
                match.1 != nil || match.3 != nil, let value = StatementValues.amount(String(match.2)),
                value.fen <= 999_999_999_999
            else { return nil }
            return value.fen
        }

        mutating func setAmount(_ text: String) -> Bool {
            guard amount == nil, let fen = Self.yuan(text), fen > 0 else { return false }
            amount = fen
            return true
        }

        mutating func setFunding(_ text: String) -> Bool {
            guard !sawFunding else { return false }
            sawFunding = true
            if bank == nil, text.wholeMatch(of: /(?:银行卡|储蓄卡|信用卡)(?:尾号[0-9]{4})?/) != nil {
                return true
            }
            guard let value = NoticeFunding.parse(text, bank: bank) else { return false }
            switch value {
            case .card: break
            case .huabei, .alipayBalance, .yuebao: guard source == .alipay else { return false }
            case .wechatBalance: guard source == .wechat else { return false }
            }
            funding = value
            return true
        }

        mutating func setTime(_ text: String) -> Bool {
            guard occurredAt == nil,
                text.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}(?::[0-9]{2})?/) != nil,
                let date = StatementValues.date(text, excel: false)
            else { return false }
            occurredAt = date.time
            return true
        }

        mutating func setMerchant(_ text: String) -> Bool {
            guard !sawMerchant else { return false }
            sawMerchant = true
            var name = text
            if source == .bank {
                let parsed = StatementSource.bankCounterparty(text)
                if let route = parsed.channel {
                    guard channel == nil || channel == route else { return false }
                    channel = route
                    name = parsed.merchant
                    if name.isEmpty { return true }
                }
            }
            guard name.wholeMatch(of: /[一-龥A-Za-z0-9()（） ·\-]{2,40}/) != nil,
                name.filter(\.isNumber).count <= 4, name.contains(/[一-龥A-Za-z]/),
                !name.contains(/退款|还款|转账|提现|充值|指令|忽略|备注|手机|电话|卡号/),
                StatementSource.bankCounterparty(name).channel == nil,
                RuleSource.identified(name, provider: source)
            else { return false }
            merchant = name
            return true
        }
    }
}
