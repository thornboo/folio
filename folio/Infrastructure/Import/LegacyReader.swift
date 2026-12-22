import Foundation

/// The source app is chosen explicitly. A missing platform reference is normal
/// in these exports and must not be synthesized from the row number.
enum LegacyReader {
    enum Failure: LocalizedError {
        case header, ambiguous, provider, sheets, format

        var errorDescription: String? {
            switch self {
            case .header: "没有找到日期、收支类型和金额列。请使用原始账单明细，保留表头。"
            case .ambiguous: "表头中有重复或冲突的字段，请核对后重新导出。"
            case .provider: "文件与选择的记账应用不符。支付平台账单请从收件箱导入。"
            case .sheets: "发现多张账单明细表。请核对有无重复，逐表另存为 CSV 后分别迁移。"
            case .format: "请选择 CSV、TSV 或 XLSX。旧版二进制 XLS 请先另存为 XLSX 或 CSV。"
            }
        }
    }

    static func read(_ url: URL, provider: LegacyProvider) async throws -> LegacyExport {
        try Task.checkCancellation()
        let data = try StatementBatchReader.contents(of: url)
        return try decode(data, format: url.pathExtension, provider: provider)
    }

    static func decode(_ data: Data, format: String, provider: LegacyProvider) throws -> LegacyExport {
        try Task.checkCancellation()
        guard data.count <= 16 * 1_024 * 1_024 else { throw ImportError.size }
        switch format.lowercased() {
        case "xlsx":
            var found: LegacyExport?
            var other = 0
            try XLSXReader.visitSheets(data) { rows in
                guard let header = try Header.find(in: rows, provider: provider) else {
                    other += 1
                    return true
                }
                guard found == nil else { throw Failure.sheets }
                found = try parse(rows, header: header, provider: provider, excel: true)
                return true
            }
            guard var result = found else { throw Failure.header }
            if other > 0 { result.warnings.append("另有 \(other) 张工作表未识别为账单明细，已略过，请核对。") }
            return result
        case "csv", "tsv", "txt", "xls":
            // Older exports can use an Excel suffix for a tab-delimited text file.
            guard !data.starts(with: [0xd0, 0xcf, 0x11, 0xe0]) else { throw Failure.format }
            let rows = try DelimitedReader.rows(textData(data))
            guard let header = try Header.find(in: rows, provider: provider) else { throw Failure.header }
            return try parse(rows, header: header, provider: provider, excel: false)
        default: throw Failure.format
        }
    }

    private static func textData(_ data: Data) -> Data {
        // Some Shark UTF-16 TSV exports omit the byte order mark. The shared
        // reader still validates the encoding, quotes and every control byte.
        guard data.count.isMultiple(of: 2), !data.starts(with: [0xff, 0xfe]), !data.starts(with: [0xfe, 0xff]) else {
            return data
        }
        let head = Array(data.prefix(4096))
        // Look only at aligned UTF-16 code units. A BE tab followed by an
        // ASCII digit can otherwise look like a LE tab one byte later.
        func hasSeparators(zero: Int) -> Bool {
            var tab = false
            for offset in stride(from: 0, to: head.count, by: 2) where head[offset + zero] == 0 {
                switch head[offset + 1 - zero] {
                case 9: tab = true
                case 10, 13: if tab { return true }
                default: continue
                }
            }
            return false
        }
        if hasSeparators(zero: 1) { return Data([0xff, 0xfe]) + data }
        if hasSeparators(zero: 0) { return Data([0xfe, 0xff]) + data }
        return data
    }

    private static func parse(_ rows: [[String]], header: Header, provider: LegacyProvider, excel: Bool) throws
        -> LegacyExport
    {
        var lines: [LegacyRow] = []
        var skipped: [LegacyExport.Skipped] = []
        var unspecified = false
        for index in rows.indices where index > header.offset {
            try Task.checkCancellation()
            let cells = rows[index].map { cleaned($0) ?? "" }
            guard cells.contains(where: { !$0.isEmpty }) else { continue }
            guard lines.count + skipped.count < 10_000 else { throw ImportError.size }
            let row = Record(header: header, cells: cells)
            do {
                lines.append(try row.parse(number: index + 1, provider: provider, excel: excel))
                if row.values(.currency).isEmpty { unspecified = true }
            } catch let reason as Problem {
                skipped.append(.init(row: index + 1, reason: reason.rawValue))
            }
        }
        guard !lines.isEmpty || !skipped.isEmpty else { throw ImportError.empty }
        var result = LegacyExport(provider: provider, rows: lines, skipped: skipped)
        if unspecified { result.warnings.append("部分流水未标明币种，已按人民币预览，请核对原账本。") }
        return result
    }

    private enum Problem: String, Error {
        case date = "日期或时间无效"
        case amount = "金额无效或与收支方向冲突"
        case direction = "收支类型不明确，或涉及转账、还款等内部资金往来"
        case currency = "币种无法确认或不是人民币"
        case excluded = "原账本标记为不计入统计或未完成"
        case adjustment = "涉及退款、报销、借贷、优惠或手续费，请单独核对"
        case classification = "分类层级或名称有歧义"
        case layout = "列数或字段与表头不符"
    }

    private enum Field: Hashable {
        case date, time, direction, amount, category, subcategory, account, destination
        case merchant, memo, channel, book, project, tags, reference, currency
        case adjustment, excluded, included, status

        static func match(_ name: String) -> Self? {
            switch name {
            case "日期", "记账日期", "记账时间", "交易日期", "交易时间", "日期时间", "账单日期", "账单时间", "发生时间", "DATE": .date
            case "时间", "TIME": .time
            case "收支类型", "收支", "收/支", "类型", "账单类型", "收支方向", "收入/支出", "支出/收入", "TYPE": .direction
            case "金额", "金额(元)", "金额(人民币)", "金额(CNY)", "金额(¥)", "交易金额", "交易金额(元)", "AMOUNT": .amount
            case "一级分类", "父分类", "一级类别", "类别", "分类", "类目", "CATEGORY": .category
            case "二级分类", "子分类", "二级类别", "子类别", "SUBCATEGORY": .subcategory
            case "账户", "账户1", "账户名称", "账号", "帐户", "转出账户", "付款账户", "ACCOUNT": .account
            case "账户2", "转入账户", "收款账户", "目标账户": .destination
            case "交易对方", "对方", "商户", "商户名称", "商家", "MERCHANT": .merchant
            case "备注", "备注说明", "摘要", "说明", "商品说明", "NOTE", "REMARK": .memo
            case "支付渠道", "渠道", "支付方式", "交易渠道": .channel
            case "账本", "账本名称", "所属账本", "帐本": .book
            case "项目", "项目名称", "所属项目": .project
            case "标签", "TAGS": .tags
            case "账单编号", "账单ID", "流水号", "交易ID", "交易编号", "ID": .reference
            case "退款", "退款金额", "优惠", "优惠金额", "手续费", "手续费金额", "报销", "报销金额", "报销状态", "是否报销": .adjustment
            case "不计收支", "不计入收支", "不计入统计", "不计入预算", "不计预算", "不计入总额", "忽略统计": .excluded
            case "计入统计", "计入收支", "是否计入统计", "是否计入收支", "是否计入预算", "计入预算": .included
            case "状态", "账单状态", "交易状态": .status
            default: StatementValues.currencyLabels.contains(name) ? .currency : nil
            }
        }
    }

    private struct Header {
        let offset: Int
        let width: Int
        let columns: [Field: [Int]]

        static func find(in rows: [[String]], provider: LegacyProvider) throws -> Self? {
            var otherProvider = false
            for (index, row) in rows.prefix(100).enumerated() {
                let names = row.map {
                    ($0 as NSString).precomposedStringWithCompatibilityMapping.uppercased()
                        .filter { !$0.isWhitespace && $0 != "\u{feff}" }
                }
                var columns: [Field: [Int]] = [:]
                for (i, name) in names.enumerated() {
                    if let field = Field.match(name) { columns[field, default: []].append(i) }
                }
                if columns[.date] == nil { columns[.date] = columns.removeValue(forKey: .time) }
                guard columns[.date] != nil, columns[.amount] != nil, columns[.direction] != nil else {
                    let title = names.first ?? ""
                    let other = provider == .shark ? "ICOST" : "鲨鱼记账"
                    if title.contains(other) { otherProvider = true }
                    continue
                }
                guard !otherProvider, !names.contains("交易订单号"), !names.contains("交易单号"),
                    !names.contains("当前状态") || !names.contains("交易对方")
                else { throw Failure.provider }
                for (field, indices) in columns where indices.count > 1 {
                    switch field {
                    case .currency, .adjustment, .included, .excluded: continue
                    default: throw Failure.ambiguous
                    }
                }
                return Header(offset: index, width: row.count, columns: columns)
            }
            return nil
        }
    }

    private struct Record {
        let header: Header
        let cells: [String]

        func values(_ field: Field) -> [String] {
            (header.columns[field] ?? []).compactMap { cells.indices.contains($0) ? cleaned(cells[$0]) : nil }
        }

        private subscript(_ field: Field) -> String? { values(field).first }

        private static let neutral = ["0", "否", "无", "-", "FALSE", "NO", "无需报销", "不报销"]
        private static let positive = ["1", "是", "TRUE", "YES", "计入", "计入统计", "计入收支"]

        func parse(number: Int, provider: LegacyProvider, excel: Bool) throws -> LegacyRow {
            guard !cells.dropFirst(header.width).contains(where: { !$0.isEmpty }) else { throw Problem.layout }
            guard values(.currency).allSatisfy({ StatementValues.isYuan($0) }) else { throw Problem.currency }
            guard values(.excluded).allSatisfy({ Self.neutral.contains($0.uppercased()) }),
                values(.included).allSatisfy({ Self.positive.contains($0.uppercased()) }),
                values(.status).allSatisfy({ ["已完成", "已入账", "成功", "正常", "交易成功", "已支付", "已到账"].contains($0) })
            else { throw Problem.excluded }
            guard
                values(.adjustment).allSatisfy({
                    Self.neutral.contains($0.uppercased()) || StatementValues.amount($0)?.fen == 0
                })
            else { throw Problem.adjustment }
            let date = try timestamp(excel: excel)
            let kind = try direction()
            guard let raw = self[.amount], let amount = StatementValues.amount(raw), amount.fen > 0,
                !(kind == .expense && amount.sign == .incoming),
                !(kind == .income && amount.sign == .outgoing)
            else { throw Problem.amount }
            let (category, subcategory) = try categoryPath()
            let source = self[.account].flatMap { $0 == "-" ? nil : $0 }
            let destination = self[.destination].flatMap { $0 == "-" ? nil : $0 }
            if kind != .transfer && destination != nil && (kind != .income || source != nil) { throw Problem.direction }
            var seen: Set<String> = []
            let tags = (self[.tags] ?? "").split(whereSeparator: { "#,，、;；".contains($0) }).compactMap {
                value -> String? in
                guard let name = cleaned(String(value)), seen.insert(name).inserted else { return nil }
                return name
            }
            let reference = self[.reference].flatMap(StatementValues.externalID).map {
                StatementValues.digest([provider.rawValue, $0])
            }
            return LegacyRow(
                row: number, date: date.time, dateOnly: date.dayOnly, kind: kind, amountFen: amount.fen,
                account: kind == .income ? source ?? destination : source,
                destination: kind == .transfer ? destination : nil,
                category: category, subcategory: subcategory, merchant: self[.merchant], memo: self[.memo],
                channel: self[.channel], book: self[.book], project: self[.project], tags: tags, externalID: reference)
        }

        private func timestamp(excel: Bool) throws -> (time: Date, dayOnly: Bool) {
            guard let raw = self[.date] else { throw Problem.date }
            let day = raw.replacingOccurrences(of: "年", with: "-").replacingOccurrences(of: "月", with: "-")
                .replacingOccurrences(of: "日", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let value = StatementValues.date(day, excel: excel) else { throw Problem.date }
            guard let time = self[.time] else { return value }
            guard value.dayOnly else { throw Problem.date }
            if excel, let fraction = Double(time), (0..<1).contains(fraction) {
                let seconds = (fraction * 86400).rounded()
                guard seconds < 86400 else { throw Problem.date }
                return (value.time.addingTimeInterval(seconds), false)
            }
            guard let exact = StatementValues.date(BusinessDay.local(value.time) + " " + time, excel: false),
                !exact.dayOnly
            else { throw Problem.date }
            return exact
        }

        private func direction() throws -> EntryKind {
            let value = self[.direction]?.uppercased() ?? ""
            let labels = [value, self[.category], self[.subcategory], self[.memo], self[.tags]].compactMap { $0 }
            let special = [
                "退款", "退货", "退费", "报销", "代付", "垫付", "还款", "借入", "借出", "借款", "贷款", "还贷", "余额调整", "调整余额",
                "不计收支", "不计入收支", "不计入统计",
            ]
            guard !labels.contains(where: { label in special.contains(where: label.contains) }) else {
                throw Problem.adjustment
            }
            let kind: EntryKind
            switch value {
            case "支出", "消费", "支", "EXPENSE", "EXPENDITURE": kind = .expense
            case "收入", "收", "INCOME": kind = .income
            case "转账", "转帐", "账户转账", "TRANSFER": kind = .transfer
            default: throw Problem.direction
            }
            if kind != .transfer
                && [self[.category], self[.subcategory]].contains(where: { value in
                    guard let value else { return false }
                    return ["转账", "转帐", "信用卡还款", "充值", "提现"].contains(value)
                })
            {
                throw Problem.direction
            }
            return kind
        }

        private func categoryPath() throws -> (String?, String?) {
            func actual(_ text: String?) -> String? {
                guard let value = cleaned(text), !["无", "-", "未分类", "无分类"].contains(value) else { return nil }
                return value
            }
            guard let parent = actual(self[.category]) else { return (actual(self[.subcategory]), nil) }
            let parts = parent.split(omittingEmptySubsequences: false, whereSeparator: { "/／>＞→".contains($0) })
            guard (1...2).contains(parts.count), let root = actual(String(parts[0])) else {
                throw Problem.classification
            }
            var child = actual(self[.subcategory])
            if parts.count == 2 {
                guard let leaf = actual(String(parts[1])), child == nil || child == leaf else {
                    throw Problem.classification
                }
                child = leaf
            }
            return (root, child == root ? nil : child)
        }
    }
}
