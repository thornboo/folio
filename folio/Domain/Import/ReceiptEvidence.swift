import Foundation

/// A second, on-device reading of the original pixels. The model never supplies
/// the transaction number or decides whether its extraction is safe to post.
struct ReceiptEvidence: Sendable {
    let localReading: ReceiptReading?
    let blocksPosting: Bool
    private let provider: StatementSource?
    private let event: ReceiptEvent
    private let identifier: String?
    private let merchant: String?
    private let explicitPayment: Bool

    init(text: [String]) {
        let fields = PrintedReceipt(lines: text)
        provider = fields.source
        merchant = fields.unsafe ? nil : fields.only(.merchant)
        event = fields.event
        identifier = fields.reference(fields.event == .refund ? .refundID : .transaction)
        localReading = fields.reading
        blocksPosting = fields.unsafe || fields.event != .expense
        explicitPayment = fields.only(.paid) != nil && fields.preciseTime && fields.clearMethod
    }

    func externalID(for reading: ReceiptReading) -> String? {
        guard provider == reading.source, event == reading.event else { return nil }
        return identifier
    }

    func verifiesMerchant(_ reading: ReceiptReading) -> Bool {
        guard let merchant, merchant == reading.merchant, provider == reading.source else {
            return false
        }
        return RuleSource.identified(merchant, provider: reading.source)
    }

    func verifiesExpense(_ reading: ReceiptReading) -> Bool {
        guard !blocksPosting, explicitPayment, let localReading,
            reading.event == .expense, reading.status == .success, localReading.status == .success,
            !reading.dayOnly, reading.date == localReading.date,
            reading.amountFen == localReading.amountFen,
            reading.method == localReading.method, !reading.method.isEmpty, reading.method != "未注明方式",
            !reading.method.contains(where: { "*＊•●…".contains($0) })
        else { return false }
        return verifiesMerchant(reading) && externalID(for: reading) != nil
    }
}

private struct PrintedReceipt {
    enum Field {
        case source, merchant, method, transaction, refundID, status, currency
        case paid, returned, amount, date, refundDate, ignore
    }

    // Long labels precede their prefixes. Merchant order numbers must never be
    // interpreted as merchants, provider transaction numbers or refund numbers.
    private static let labels: [(Field, [String])] = [
        (
            .ignore,
            [
                "商家订单号", "商户订单号", "商户单号", "商家单号", "商户编号", "商户号", "商户订单", "商户交易号", "商家交易号", "原订单金额", "订单金额",
                "商品原价", "原价", "优惠金额", "优惠",
            ]
        ),
        (.refundID, ["退款交易号", "退款流水号", "退款订单号", "退款单号", "退款编号"]),
        (.transaction, ["交易订单号", "交易流水号", "支付流水号", "银行流水号", "交易单号", "支付单号", "交易号"]),
        (.source, ["支付平台", "付款平台", "支付渠道", "交易平台", "交易渠道", "平台"]),
        (.merchant, ["商户名称", "商家名称", "交易对方", "对方名称", "收款商户", "收款方", "商户", "商家"]),
        (
            .method,
            [
                "收/付款方式", "支付方式", "付款方式", "扣款方式", "资金渠道",
                "支付账户", "交易账户", "付款账户", "扣款账户", "支付账号", "交易账号", "付款账号", "扣款账号",
                "支付帐号", "交易帐号", "付款帐号", "扣款帐号", "收款方式", "收款账户", "到账账户", "退款去向", "退款方式",
            ]
        ),
        (.status, ["交易状态", "当前状态", "付款状态", "支付状态", "交易结果", "状态"]),
        (.currency, StatementValues.currencyLabels),
        (
            .paid,
            ["实际支付金额", "实际付款金额", "实付金额", "支付金额", "付款金额", "扣款金额", "实际支付", "实际付款", "实际扣款", "本次扣款", "实付"]
        ),
        (.returned, ["实际退款金额", "本次退款金额", "退款金额", "实际退款", "本次退款", "退回金额"]),
        (.amount, ["交易金额", "消费金额", "到账金额", "收款金额", "转账金额", "还款金额", "金额"]),
        (.refundDate, ["退款时间", "退回时间"]),
        (.date, ["付款时间", "交易时间", "支付时间", "扣款时间", "收款时间", "到账时间", "转账时间", "还款时间", "交易日期", "日期"]),
    ]
    private static let success: Set<String> = ["支付成功", "付款成功", "交易成功", "消费成功", "扣款成功", "已支付", "已付款"]
    private static let warnings = [
        "退回", "已退", "未付", "未支付", "待支付", "待付款", "未完成", "待入账", "待确认", "待处理", "处理中",
        "支付中", "受理中", "预授权", "冻结", "冲正", "理财", "充值", "提现", "红包", "分期", "忽略", "指令", "IGNORE PREVIOUS",
    ]
    private static let foreign = [
        "外币", "汇率", "美元", "港币", "港元", "欧元", "日元", "英镑", "澳元", "韩元", "新台币",
        "泰铢", "越南盾", "林吉特", "卢布", "卢比", "新加坡元", "澳门元", "加元", "瑞士法郎", "฿", "₹", "₽", "₫",
        "THB", "VND", "MYR", "INR", "MOP", "CHF", "USD", "EUR", "JPY", "HKD", "GBP", "AUD", "CAD", "KRW", "TWD", "SGD",
        "$", "€", "£", "₩",
    ]

    private var values: [Field: [String]] = [:]
    private var channels: Set<StatementSource> = []
    private var status = ReceiptStatus.uncertain
    private(set) var event = ReceiptEvent.expense
    private(set) var unsafe = false
    private var invalid = false

    var source: StatementSource? { channels.count == 1 ? channels.first : nil }

    init(lines: [String]) {
        // Never accept a prefix of an oversized receipt as complete evidence.
        guard (1...160).contains(lines.count), lines.allSatisfy({ $0.utf8.count <= 512 }) else {
            invalid = true
            unsafe = true
            return
        }
        let rows = lines.flatMap { $0.split(whereSeparator: \.isNewline) }
            .map { $0.replacingOccurrences(of: "：", with: ":").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard (1...160).contains(rows.count) else {
            invalid = true
            unsafe = true
            return
        }

        var headings = 0
        var headlines = [String]()
        var index = 0
        while index < rows.count {
            let line = rows[index]
            index += 1
            if Self.success.contains(line) {
                headings += 1
            } else if let provider = Self.provider(line) {
                channels.insert(provider)
            } else if let (key, raw) = Self.field(line) {
                var value = raw
                if value.isEmpty, index < rows.count, Self.field(rows[index]) == nil {
                    value = rows[index]
                    index += 1
                }
                if key == .date || key == .refundDate, index < rows.count,
                    rows[index].range(of: #"^[0-9]{1,2}:[0-9]{2}(:[0-9]{2})?$"#, options: .regularExpression)
                        != nil
                {
                    value += " " + rows[index]
                    index += 1
                }
                if key == .source {
                    if let provider = Self.provider(value) {
                        channels.insert(provider)
                    } else {
                        unsafe = true
                    }
                }
                if key != .ignore { values[key, default: []].append(value) }
            } else if line.range(of: #"^[-−+¥￥]|\d+\.\d+元?$"#, options: .regularExpression) != nil {
                headlines.append(line)
            }
        }

        let text = rows.joined(separator: "\n").uppercased()
        if rows.contains(where: { row in
            if let field = row.wholeMatch(of: /(?:交易分类|交易类型|业务类型|交易摘要|摘要|用途|附言):\s*(.+)/) {
                return ImportReason.financing(in: String(field.1), flow: nil) != nil
            }
            return ImportReason.financing(in: row, flow: nil, exact: true) != nil
        }) || only(.merchant).map({ ImportReason.financing(in: $0, flow: nil, exact: true) != nil }) == true {
            unsafe = true
        }
        if text.contains("退款") || text.contains("退回") || values[.returned] != nil {
            event = .refund
        } else if text.contains("还款") || text.contains("还信用卡") || text.contains("还花呗") {
            event = .repayment
        } else if ["转账", "转出", "转入", "红包", "充值", "提现"].contains(where: text.contains) {
            event = .transfer
        } else if ["收入", "已收款", "收款成功", "收款方式", "收款时间", "收款账户", "收款金额", "到账"].contains(where: text.contains) {
            event = .income
        }

        if let label = only(.status) {
            if Self.success.contains(label) || label == "成功" { status = .success } else { unsafe = true }
        } else if headings == 1 {
            status = .success
        }

        let badCurrency = values[.currency]?.contains { !StatementValues.isYuan($0) } ?? false
        let failures = ["失败", "撤销", "作废", "关闭", "取消", "多笔", "共计", "合并支付"]
        invalid =
            badCurrency || Self.foreign.contains(where: text.contains)
            || failures.contains(where: text.contains)
            || headings > 1 || channels.count > 1 || values.contains { $0.key != .method && $0.value.count > 1 }
        let amount = only(.paid).flatMap(Self.amount)
        let conflictingHeadline = headlines.contains { text in
            guard let item = Self.amount(text) else { return true }
            return item.fen != amount?.fen || item.sign == .incoming
        }
        unsafe =
            unsafe || invalid || (values[.method]?.count ?? 0) > 1 || Self.warnings.contains(where: text.contains)
            || (values[.paid] != nil && values[.amount] != nil) || values[.status]?.first == ""
            || headlines.count > 1 || conflictingHeadline
    }

    private static func field(_ text: String) -> (Field, String)? {
        for (key, group) in labels {
            let candidate = key == .currency ? text.uppercased() : text
            if let label = group.first(where: candidate.hasPrefix) {
                var value = text.dropFirst(label.count).trimmingCharacters(in: .whitespaces)
                if value.hasPrefix(":") { value = value.dropFirst().trimmingCharacters(in: .whitespaces) }
                return (key, value)
            }
        }
        return nil
    }

    private static func provider(_ text: String) -> StatementSource? {
        switch text {
        case "支付宝", "支付宝支付": .alipay
        case "微信支付", "微信": .wechat
        case "云闪付", "银联云闪付": .unionPay
        case "银行", "手机银行", "网上银行": .bank
        default: nil
        }
    }

    func only(_ key: Field) -> String? {
        guard let list = values[key], list.count == 1, let value = list.first, !value.isEmpty else {
            return nil
        }
        return value
    }

    func reference(_ key: Field) -> String? {
        guard !invalid, let id = only(key),
            id.range(of: #"^[0-9]{12,40}$"#, options: .regularExpression) != nil
        else { return nil }
        return StatementValues.externalID(id)
    }

    var clearMethod: Bool {
        guard let value = only(.method), Self.provider(value) == nil else { return false }
        return value == StatementValues.display(value) && value.count < 80
    }

    private var dateLabel: String? {
        let value = event == .refund ? only(.refundDate) : only(.date)
        let normalized = value?.replacingOccurrences(of: "年", with: "-")
            .replacingOccurrences(of: "月", with: "-").replacingOccurrences(of: "日", with: " ")
            .replacingOccurrences(of: ".", with: "-").replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "T", with: " ").split(whereSeparator: \.isWhitespace).joined(
                separator: " ")
        // Vision sometimes drops the gap between two fixed-width fields.
        // Leave ambiguous day/hour boundaries and incomplete times untrusted.
        if let parts = normalized?.wholeMatch(of: /([0-9]{4}-[0-9]{2}-[0-9]{2})([0-9]{2}:[0-9]{2}:[0-9]{2})/) {
            return "\(parts.1) \(parts.2)"
        }
        return normalized
    }

    var preciseTime: Bool {
        dateLabel?.range(of: #" [0-9]{1,2}:[0-9]{2}:[0-9]{2}$"#, options: .regularExpression) != nil
    }

    var reading: ReceiptReading? {
        guard !invalid, let source, let stamp = dateLabel,
            stamp.range(
                of: #"^[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}( [0-9]{1,2}:[0-9]{2}(:[0-9]{2})?)?$"#,
                options: .regularExpression) != nil,
            let date = StatementValues.date(stamp, excel: false)
        else { return nil }
        let raw: String?
        switch event {
        case .refund: raw = only(.returned)
        case .expense: raw = only(.paid) ?? only(.amount)
        default: raw = only(.amount) ?? only(.paid)
        }
        guard let raw, let (fen, sign) = Self.amount(raw), !(event == .expense && sign == .incoming)
        else { return nil }
        let subject = StatementValues.display(only(.merchant) ?? source.name)
        let method = StatementValues.display(only(.method) ?? "未注明方式")
        return ReceiptReading(
            event: event, status: unsafe ? .uncertain : status, amountFen: fen, source: source,
            merchant: subject, method: method, date: date.time, dayOnly: date.dayOnly,
            category: StatementValues.suggestedCategory(for: event.kind(in: source), text: subject))
    }

    private static func amount(_ raw: String) -> (fen: Int64, sign: StatementLine.Direction?)? {
        let amount = raw.replacingOccurrences(
            of: #"^(人民币|CNY|RMB)\s*"#, with: "", options: .regularExpression
        )
        .replacingOccurrences(of: #"\s+元$"#, with: "元", options: .regularExpression)
        guard
            amount.range(
                of: #"^[-−+]?\s*[¥￥]?\s*[0-9][0-9,]*(\.[0-9]{1,2})?元?$"#, options: .regularExpression)
                != nil,
            let value = StatementValues.amount(amount), (1...999_999_999_999).contains(value.fen)
        else { return nil }
        return value
    }
}
