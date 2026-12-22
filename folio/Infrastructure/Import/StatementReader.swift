import Foundation

enum StatementReader {
    static func read(_ url: URL, preferredSource: StatementSource?, alias: String) async throws -> StatementDocument {
        try Task.checkCancellation()
        let data = try StatementBatchReader.contents(of: url)
        try Task.checkCancellation()
        return try decode(data, format: url.pathExtension, preferredSource: preferredSource, alias: alias)
    }

    static func decode(
        _ data: Data, format: String, preferredSource: StatementSource? = nil, alias: String = ""
    ) throws -> StatementDocument {
        let rows: [[String]]
        let excel = format.lowercased() == "xlsx"
        switch format.lowercased() {
        case "csv", "tsv": rows = try DelimitedReader.rows(data)
        case "xlsx": rows = try XLSXReader.rows(data)
        default: throw ImportError.unsupported
        }
        return try decode(
            rows: rows, file: StatementValues.hash(data), preferredSource: preferredSource, alias: alias, excel: excel)
    }

    /// A mail table follows the same source, money and identity checks as an exported file.
    static func decode(
        rows: [[String]], file: String, preferredSource: StatementSource? = nil, alias: String = "", excel: Bool = false
    ) throws -> StatementDocument {
        let header = try StatementHeader(rows, preferredSource: preferredSource)
        let scope = StatementValues.digest([cleaned(alias) ?? ""])
        var lines: [StatementLine] = []
        var skipped: [StatementDocument.Skipped] = []
        for index in rows.indices where index > header.offset {
            try Task.checkCancellation()
            let cells = rows[index].map { cleaned($0) ?? "" }
            guard cells.contains(where: { !$0.isEmpty }) else { continue }
            if let value = cells.first, value.hasPrefix("---") || value.hasPrefix("共计") || value.hasPrefix("合计") {
                continue
            }
            guard lines.count + skipped.count < 10_000 else { throw ImportError.size }
            let row = StatementRow(header: header, cells: cells)
            do {
                lines.append(try row.parse(number: index + 1, scope: scope, file: file, excel: excel))
            } catch let problem as InvalidLine {
                skipped.append(.init(row: index + 1, reason: problem.rawValue))
            }
        }
        guard !lines.isEmpty || !skipped.isEmpty else { throw ImportError.empty }
        let period = StatementPeriodReader.read(rows.prefix(header.offset), lines: lines)
        return StatementDocument(
            source: header.source, scope: scope, lines: lines, skipped: skipped, declaredPeriod: period)
    }
}

extension StatementDocument {
    /// Known failed payments are safe to skip. Preserve any other unreadable rows
    /// in the original statement for explicit review before importing the file.
    var requiresManualReview: Bool { skipped.contains { $0.reason != InvalidLine.failed.rawValue } }
}

private enum InvalidLine: String, Error {
    case date = "交易时间无效"
    case amount = "金额或收支方向无效"
    case currency = "仅支持人民币，请核对币种"
    case failed = "交易未成功"
    case unsettled = "资金冻结、交易未结算或已撤销，请核对正式入账记录"
    case layout = "列数与表头不符"
}

private struct StatementHeader {
    let offset: Int
    let source: StatementSource
    let width: Int
    let columns: [String: Int]

    static let dates = ["交易时间", "交易日期", "交易创建时间", "付款时间", "日期", "入账日期", "记账日期"]
    static let amounts = ["金额", "金额(元)", "交易金额", "交易金额(元)", "发生额", "交易金额(人民币)"]
    static let deposits = ["交易金额(收入)", "收入金额", "收入", "贷方发生额", "贷方金额", "收入金额(元)"]
    static let withdrawals = ["交易金额(支出)", "支出金额", "支出", "借方发生额", "借方金额", "支出金额(元)"]
    static let parties = ["交易对方", "商户名称", "商户", "对方户名", "对方名称"]
    // Keep the original fallback order for display and import identity. A
    // description, product or location alone cannot identify the counterparty.
    static let merchants = ["交易对方", "商户名称", "商户", "对方户名", "交易场所", "对方名称", "交易摘要", "摘要", "交易描述", "商品名称"]

    init(_ rows: [[String]], preferredSource: StatementSource?) throws {
        for (index, row) in rows.prefix(100).enumerated() {
            let names = row.map {
                ($0 as NSString).precomposedStringWithCompatibilityMapping.uppercased()
                    .filter { !$0.isWhitespace && $0 != "\u{feff}" }
            }
            let labels = Set(names)
            guard !labels.isDisjoint(with: Self.dates), !labels.isDisjoint(with: Self.merchants),
                !labels.isDisjoint(with: Self.amounts)
                    || (!labels.isDisjoint(with: Self.deposits) && !labels.isDisjoint(with: Self.withdrawals))
            else { continue }

            // Generic exports share column names such as 流水号. Only consider
            // statement titles above the header, never merchant or payment rows.
            var hints = Set<StatementSource>()
            for row in rows.prefix(index) {
                guard let value = row.first else { continue }
                let title = value.filter { !$0.isWhitespace && $0 != "\u{feff}" }
                if title.contains("云闪付") { hints.insert(.unionPay) }
                guard ["账单", "明细", "交易记录", "流水"].contains(where: title.contains) else { continue }
                if title.hasPrefix("支付宝") { hints.insert(.alipay) }
                if title.hasPrefix("微信支付") || title.hasPrefix("微信账单") { hints.insert(.wechat) }
                if title.contains("银行") && !title.contains("云闪付") && !title.contains("微信支付")
                    && !title.contains("支付宝")
                {
                    hints.insert(.bank)
                }
            }
            if labels.contains("交易订单号") || labels.contains("收/付款方式") || labels.contains("交易创建时间") {
                hints.insert(.alipay)
            }
            if labels.contains("交易单号") && (labels.contains("当前状态") || labels.contains("商户单号")) {
                hints.insert(.wechat)
            }
            if labels.contains("银行流水号") { hints.insert(.bank) }
            guard hints.count <= 1 else { throw ImportError.source }
            let inferred = hints.first
            if let preferredSource, let inferred, preferredSource != inferred { throw ImportError.source }
            guard
                let provider = preferredSource ?? inferred
                    ?? (labels.contains("流水号") || !labels.isDisjoint(with: Self.deposits) ? .bank : nil)
            else { throw ImportError.source }
            var columns: [String: Int] = [:]
            for (i, name) in names.enumerated() where !name.isEmpty {
                guard columns.updateValue(i, forKey: name) == nil else { throw ImportError.header }
            }
            self.offset = index
            self.source = provider
            self.width = names.count
            self.columns = columns
            return
        }
        throw ImportError.header
    }
}

private struct StatementRow {
    let header: StatementHeader
    let cells: [String]
    private let directions = ["收/支", "收支", "收支类型", "收支方向", "借贷标志", "借贷方向", "方向"]

    func value(_ names: [String]) -> String {
        for name in names {
            if let i = header.columns[name], cells.indices.contains(i),
                !["", "/", "-", "--"].contains(cells[i])
            {
                return cells[i]
            }
        }
        return ""
    }

    func parse(number: Int, scope: String, file: String, excel: Bool) throws -> StatementLine {
        guard !cells.dropFirst(header.width).contains(where: { !$0.isEmpty }) else { throw InvalidLine.layout }
        let statuses = ["交易状态", "当前状态", "状态", "交易结果"]
        let status = value(statuses)
        guard !["支付失败", "交易失败", "付款失败", "已取消", "已作废", "失败", "未支付"].contains(status)
        else { throw InvalidLine.failed }
        let trade = (["交易分类", "交易类型", "业务类型", "交易摘要", "摘要"] + directions)
            .map { value([$0]) }.joined(separator: " ")
        // A provisional row can share its order number with the final payment or return.
        // Keep it out of source_events. Merchant and product names are not status fields.
        let progress = (statuses + ["入账状态", "结算状态", "退款状态"]).map { value([$0]) }.joined(separator: " ")
        let state = progress + " " + trade
        if state.contains(/预授权(?!完成|转消费)|冻结|解冻|押金|撤销|冲正|取消|作废|失败|拒绝|已关闭|交易关闭/)
            || state.contains(/[待未](?:入账|结算|到账|支付|付款|收款|确认|处理|完成|成功)|(?:处理|支付|申请|审核|受理|退款|退回|入账|结算)中/)
            || state.contains(/退款已?(?:申请|受理|审核)|申请退款|待退款/)
        {
            throw InvalidLine.unsettled
        }
        var label = value(StatementHeader.dates)
        let day = value(["交易日期", "日期"])
        if !day.isEmpty, label.contains(":"), label.count <= 8 {
            label = day + " " + label
        } else {
            let time = value(["交易时刻", "时间"])
            if !label.contains(":"), time.contains(":") { label += " " + time }
        }
        guard let stamp = StatementValues.date(label, excel: excel) else { throw InvalidLine.date }
        let (fen, direction) = try money()
        let party = value(StatementHeader.merchants)
        let item = value(["商品说明", "商品", "商品名称", "交易描述", "附言"])
        let merchant = StatementValues.display(party.isEmpty ? item : party)
        let payment = value(["收/付款方式", "付款方式", "支付方式", "收款方式", "支付渠道", "资金渠道", "交易账户"])
        let method = StatementValues.display(payment)
        let identifier = value(["交易订单号", "交易单号", "交易号", "交易流水号", "流水号", "银行流水号", "交易序号"])
        let external = StatementValues.externalID(identifier)
        let (kind, reason) = classify(trade: trade, party: party, item: item, status: status, flow: direction)
        let id = StatementValues.eventID(
            source: header.source, scope: scope, kind: kind, reference: external ?? file + "#" + String(number),
            direction: direction, fen: fen, date: stamp.time, dayOnly: stamp.dayOnly, merchant: merchant,
            method: method,
            reason: reason)
        let category = StatementValues.suggestedCategory(for: kind, text: trade + " " + merchant + " " + item)
        return StatementLine(
            id: id, row: number, kind: kind, direction: direction, amountFen: fen,
            date: stamp.time, dateOnly: stamp.dayOnly, merchant: merchant.isEmpty ? header.source.name : merchant,
            method: method.isEmpty ? "未注明方式" : method, category: category, externalID: external, reason: reason,
            identifiedMerchant: !party.isEmpty && merchant.utf8.elementsEqual(value(StatementHeader.parties).utf8),
            transactionCategory: StatementValues.suggestedCategory(for: kind, text: trade + " " + item),
            confirmedRefund: kind == .refund
                && [
                    "退款成功", "退款完成", "已退款", "退款到账", "已退回", "已到账", "已入账", "交易成功", "退货成功", "成功",
                ].contains(status))
    }

    private func money() throws -> (Int64, StatementLine.Direction?) {
        for column in StatementValues.currencyLabels
        where header.columns[column] != nil {
            if !StatementValues.isYuan(value([column])) {
                throw InvalidLine.currency
            }
        }

        // Some bank exports include both signed totals and debit/credit columns.
        // Require agreement across all populated columns instead of picking the first.
        var fen: Int64?
        var flow: StatementLine.Direction?
        func check(_ direction: StatementLine.Direction) throws {
            if let flow, flow != direction { throw InvalidLine.amount }
            flow = direction
        }
        func read(_ columns: [String], as direction: StatementLine.Direction? = nil) throws -> Bool {
            var populated = false
            for name in columns {
                let raw = value([name])
                guard !raw.isEmpty else { continue }
                guard let amount = StatementValues.amount(raw) else { throw InvalidLine.amount }
                if direction != nil && amount.fen == 0 { continue }
                guard amount.fen > 0, fen == nil || fen == amount.fen else { throw InvalidLine.amount }
                fen = amount.fen
                if let direction { try check(direction) }
                if let sign = amount.sign { try check(sign) }
                populated = true
            }
            return populated
        }
        _ = try read(StatementHeader.amounts)
        let deposit = try read(StatementHeader.deposits, as: .incoming)
        let withdrawal = try read(StatementHeader.withdrawals, as: .outgoing)
        guard let fen else { throw InvalidLine.amount }
        if !deposit && !withdrawal
            && (!value(StatementHeader.deposits).isEmpty || !value(StatementHeader.withdrawals).isEmpty)
        {
            throw InvalidLine.amount
        }

        var hasLabel = false
        var unclear = false
        for name in directions where header.columns[name] != nil {
            switch value([name]) {
            case "支出", "支", "出", "借", "借方", "付款", "转出": try check(.outgoing)
            case "收入", "收", "入", "贷", "贷方", "收款", "转入": try check(.incoming)
            case "": continue
            default: unclear = true
            }
            hasLabel = true
        }
        let missing = !hasLabel && directions.contains { header.columns[$0] != nil }
        return (fen, unclear || missing ? nil : flow)
    }

    private func classify(
        trade: String, party: String, item: String, status: String, flow: StatementLine.Direction?
    ) -> (EvidenceKind, ImportReason?) {
        let text = trade + " " + party + " " + item
        if trade.contains("退款") || trade.contains("退货") || (flow == .incoming && text.contains("退款"))
            || (flow != .outgoing && status.contains("退款"))
        {
            return (.refund, .refund)
        }
        // Keep these rows as evidence only. The user must identify a separately recorded cash movement.
        let description = ["附言", "交易描述", "用途", "交易用途", "备注"].map { value([$0]) }.joined(separator: " ")
        if let reason = ImportReason.financing(in: trade + " " + description, flow: flow)
            ?? ImportReason.financing(in: item, flow: flow, exact: true)
            ?? ImportReason.financing(in: party, flow: flow, exact: true)
        {
            return (.other, reason)
        }
        if text.contains("还款") || text.contains("还信用卡") || text.contains("还花呗") { return (.repayment, .repayment) }
        let salary = flow == .incoming && (party.contains("工资代发") || trade.contains("工资薪金"))
        if (!salary && text.contains("理财"))
            || ["转账", "充值", "提现", "转入", "转出", "红包", "余额宝", "零钱通"].contains(where: { text.contains($0) })
        {
            return (.transfer, .transfer)
        }
        guard let flow else { return (.other, .unclearFlow) }
        let kind: EvidenceKind = flow == .incoming ? .credit : (header.source == .bank ? .debit : .payment)
        if status.contains("退款") || status.contains("退回") || status.contains("已退") { return (kind, .refundNotice) }
        let completed = [
            "成功", "交易成功", "支付成功", "付款成功", "已支付", "已付款", "已完成", "交易完成", "收款成功", "已收款", "已到账", "已入账", "已存入零钱", "已转账",
        ]
        if !completed.contains(status) && !(header.source == .bank && status.isEmpty) {
            return (kind, .unclearStatus)
        }
        return (kind, nil)
    }
}
