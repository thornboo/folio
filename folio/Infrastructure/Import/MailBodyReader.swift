import Foundation

/// Read explicit fields only. A subject, sender, unlabelled amount, payment link or
/// sentence describing a purchase cannot supply a missing field.
enum MailBodyReader {
    private static let total = ["本期应还款额", "本期应还金额", "本期应还", "本期账单金额", "本期应还款总额"]
    private static let minimum = ["最低还款额", "本期最低还款额", "最低应还款额"]
    private static let due = ["到期还款日", "最后还款日", "还款截止日", "还款日"]
    private static let receipt: Set<String> = [
        "交易时间", "交易金额", "金额", "交易对方", "商户名称", "收支", "收/支", "支付方式", "交易账户", "收/付款方式",
        "交易状态", "当前状态", "交易类型", "交易订单号", "交易单号", "银行流水号", "交易流水号", "流水号", "币种",
    ]

    static func read(_ text: String, tables: [[[String]]] = [], origin: String) throws -> MailBill.Part? {
        guard text.utf8.count <= 2 * 1_024 * 1_024 else { throw MailBillError.limit }
        let lines = text.split(whereSeparator: \.isNewline)
        guard lines.count <= 40_000 else { throw MailBillError.limit }
        var fields = [String: [String]]()
        var part = MailBill.Part(origin: origin)
        for line in lines where line.utf8.count <= 512 {
            let label = line.drop(while: \.isWhitespace)
            let raw = label.prefix { !$0.isWhitespace && $0 != ":" && $0 != "：" }
            // Embedded PDF fonts may map 日 to the visually identical Kangxi radical ⽇.
            // Normalize labels only, never merchant names or transaction references.
            let key = (String(raw) as NSString).precomposedStringWithCompatibilityMapping
            guard
                total.contains(key) || minimum.contains(key) || due.contains(key) || receipt.contains(key)
                    || StatementValues.currencyLabels.contains(key)
            else { continue }
            let value = label[raw.endIndex...].drop { $0.isWhitespace || $0 == ":" || $0 == "：" }
            guard raw.endIndex != label.endIndex else { continue }
            fields[key, default: []].append(value.trimmingCharacters(in: .whitespaces))
        }
        if total.contains(where: { fields[$0] != nil }) {
            part.summary = summary(fields)
            if part.summary == nil { part.notice = "还款摘要不完整、币种不明或金额有冲突，请核对原件。" }
        }

        // Never flatten an HTML table into a second receipt. For plain mail a
        // single labeled receipt is accepted only when its fields are unique.
        var candidates = tables
        if tables.isEmpty {
            if lines.contains(where: {
                ($0.contains(",") || $0.contains("\t")) && ($0.contains("日期") || $0.contains("时间"))
                    && ($0.contains("金额") || $0.contains("发生额"))
            }) {
                candidates = [try DelimitedReader.rows(Data(text.utf8))]
            } else if fields["交易时间"] != nil, fields["收支"] != nil || fields["收/支"] != nil {
                let keys = fields.keys.filter { receipt.contains($0) || StatementValues.currencyLabels.contains($0) }
                    .sorted()
                guard keys.allSatisfy({ fields[$0]?.count == 1 }) else {
                    part.notice = "有多组交易字段，请改用带表头的交易明细。"
                    return part
                }
                candidates = [[keys, keys.map { fields[$0]?.first ?? "" }]]
            }
        }
        for rows in candidates {
            try Task.checkCancellation()
            // Layout and repayment tables are common in bill emails.
            guard
                rows.prefix(100).contains(where: { row in
                    row.count >= 3 && row.contains { $0.contains("时间") || $0.contains("日期") }
                })
            else { continue }
            do {
                let digest = StatementValues.digest(rows.map(StatementValues.digest))
                let document = try StatementReader.decode(rows: rows, file: digest)
                part.documents.append(document)
            } catch let error as ImportError {
                if error == .size { throw MailBillError.limit }
                part.notice = "有一份明细无法识别，请核对原件。"
            }
        }
        return part.documents.isEmpty && part.summary == nil && part.notice == nil ? nil : part
    }

    private static func summary(_ fields: [String: [String]]) -> MailBill.Summary? {
        func values(_ names: [String]) -> Set<String> { Set(names.flatMap { fields[$0] ?? [] }) }
        func amount(_ value: String) -> Int64? {
            var raw = value
            for unit in ["人民币", "CNY", "RMB"] where raw.hasPrefix(unit) {
                raw = raw.dropFirst(unit.count).trimmingCharacters(in: .whitespaces)
                break
            }
            guard let parsed = StatementValues.amount(raw), parsed.sign == nil else { return nil }
            return parsed.fen
        }
        let totals = values(total)
        let minima = values(minimum)
        let dates = values(due)
        guard values(StatementValues.currencyLabels).allSatisfy(StatementValues.isYuan),
            totals.count == 1, let balance = totals.first.flatMap(amount), minima.count <= 1, dates.count <= 1
        else { return nil }
        let least = minima.first.flatMap(amount)
        if !minima.isEmpty && (least == nil || (least ?? 0) > balance) { return nil }
        var day: String?
        if let value = dates.first {
            let date = value.replacingOccurrences(of: "年", with: "-").replacingOccurrences(of: "月", with: "-")
                .replacingOccurrences(of: "日", with: "")
            guard let stamp = StatementValues.date(date, excel: false), stamp.dayOnly else { return nil }
            day = BusinessDay.local(stamp.time)
        }
        return .init(totalFen: balance, minimumFen: least, dueDay: day)
    }
}
