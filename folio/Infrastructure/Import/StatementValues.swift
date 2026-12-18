import CryptoKit
import Foundation

enum StatementValues {
    // Long labels precede their prefixes for the image reader.
    static let currencyLabels = [
        "币种代码", "交易币种", "交易币别", "记账币种", "记账币别", "付款币种", "支付币种", "原币币种", "结算币种",
        "货币种类", "货币代码", "币种", "币别", "货币", "CURRENCY CODE", "CURRENCY",
    ]

    static func isYuan(_ value: String) -> Bool {
        ["人民币", "人民币元", "元", "CNY", "RMB", "156", "¥", "￥"].contains(value.uppercased())
    }

    static func hash(_ data: Data) -> String {
        let alphabet = Array("0123456789abcdef".utf8)
        return String(
            decoding: SHA256.hash(data: data).flatMap { [alphabet[Int($0 >> 4)], alphabet[Int($0 & 15)]] },
            as: UTF8.self)
    }

    /// Length-prefix fields so that user-controlled separators cannot change their boundaries.
    static func digest(_ fields: [String]) -> String {
        hash(Data(fields.map { "\($0.utf8.count):\($0)" }.joined().utf8))
    }

    /// Exports and images with the same platform reference must identify the same
    /// event. A file digest or image digest only deduplicates that input.
    static func eventID(
        source: StatementSource, scope: String, kind: EvidenceKind, reference: String,
        direction: StatementLine.Direction?, fen: Int64, date: Date, dayOnly: Bool, merchant: String,
        method: String, reason: ImportReason?
    ) -> String {
        digest([
            source.rawValue, scope, kind.rawValue, reference, direction?.rawValue ?? "", String(fen),
            String(Int64(date.timeIntervalSince1970)), String(dayOnly), merchant, method, reason?.rawValue ?? "",
        ])
    }

    static func externalID(_ value: String) -> String? {
        var id = value
        if id.hasPrefix("=\""), id.hasSuffix("\""), id.count > 3 {
            id = String(id.dropFirst(2).dropLast())
        }
        if id.hasPrefix("'") { id.removeFirst() }
        guard (3...160).contains(id.utf8.count), !id.allSatisfy({ $0 == "0" }),
            id.utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }),
            !["NULL", "NONE", "NIL", "NAN", "N/A", "UNKNOWN"].contains(id.uppercased()),
            !(id.lowercased().contains("e") && Double(id) != nil)
        else { return nil }
        return digest([id])
    }

    /// Store short display hints only. Never copy account, counterparty ID or free-form note columns.
    static func display(_ text: String) -> String {
        let compact = text.prefix(180).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return String(
            compact.replacingOccurrences(
                of: #"[^\s@]+@[^\s@]+|[0-9０-９](?:[ ()\-]*[0-9０-９]){5,}"#, with: "••••",
                options: .regularExpression
            ).prefix(80))
    }

    static func amount(_ text: String) -> (fen: Int64, sign: StatementLine.Direction?)? {
        var raw = text.replacingOccurrences(of: "￥", with: "¥")
        if raw.hasSuffix("元") { raw.removeLast() }
        if raw.hasPrefix("¥") { raw.removeFirst() }
        raw = raw.trimmingCharacters(in: .whitespaces)
        let sign: StatementLine.Direction?
        switch raw.first {
        case "-", "−":
            sign = .outgoing
            raw.removeFirst()
        case "+":
            sign = .incoming
            raw.removeFirst()
        default: sign = nil
        }
        if raw.hasPrefix("¥") { raw.removeFirst() }
        if raw.contains(",") {
            guard raw.range(of: #"^[0-9]{1,3}(,[0-9]{3})+(\.[0-9]{1,2})?$"#, options: .regularExpression) != nil
            else { return nil }
            raw.removeAll { $0 == "," }
        }
        guard let fen = Yuan.parse(raw) else { return nil }
        return (fen, sign)
    }

    /// Calendar labels in domestic exports follow the same local business dates as manual entries.
    static func date(_ value: String, excel: Bool) -> (time: Date, dayOnly: Bool)? {
        let calendar = Calendar(identifier: .gregorian)
        if excel, value.utf8.count < 28, let serial = Double(value), (2...100_000).contains(serial) {
            let base = DateComponents(year: 1899, month: 12, day: 30)
            guard let baseDate = calendar.date(from: base),
                let midnight = calendar.date(byAdding: .day, value: Int(serial), to: baseDate)
            else { return nil }
            let seconds = ((serial - serial.rounded(.down)) * 86400).rounded()
            return (midnight.addingTimeInterval(seconds), seconds == 0)
        }
        let words = value.replacingOccurrences(of: "T", with: " ").split(whereSeparator: { $0.isWhitespace })
        guard (1...2).contains(words.count) else { return nil }
        let day = words[0]
        var parts = day.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "-" || $0 == "/" })
        if parts.count == 1, day.utf8.count == 8 {
            parts = [day.prefix(4), day.dropFirst(4).prefix(2), day.suffix(2)]
        }
        guard parts.count == 3, parts[0].count == 4,
            let year = Int(parts[0]), (1900...9999).contains(year),
            let month = Int(parts[1]), (1...12).contains(month),
            let number = Int(parts[2]), (1...31).contains(number)
        else { return nil }
        var components = DateComponents(year: year, month: month, day: number)
        if words.count == 2 {
            let clock = words[1].split(separator: ":", omittingEmptySubsequences: false)
            guard (2...3).contains(clock.count), let hour = Int(clock[0]), (0...23).contains(hour),
                let minute = Int(clock[1]), (0...59).contains(minute),
                let second = clock.count == 3 ? Int(clock[2]) : 0, (0...59).contains(second)
            else { return nil }
            components.hour = hour
            components.minute = minute
            components.second = second
        }
        guard components.isValidDate(in: calendar), let result = calendar.date(from: components) else { return nil }
        return (result, words.count == 1)
    }

    static func suggestedCategory(for kind: EvidenceKind, text: String) -> String? {
        if kind == .credit {
            return ["工资", "奖金", "兼职"].first { text.contains($0) }
        }
        guard kind.ordinary == .expense else { return nil }
        let clues = [
            ("餐饮", ["餐饮", "美食", "咖啡", "奶茶", "餐厅", "外卖", "早餐"]),
            ("交通", ["交通", "出行", "公交", "地铁", "打车", "滴滴", "铁路"]),
            ("购物", ["购物", "日用百货", "商超", "超市", "便利店"]),
            ("居住", ["房租", "物业", "水电", "住房"]),
            ("娱乐", ["娱乐", "电影", "游戏"]), ("医疗", ["医疗", "医院", "药店"]),
            ("学习", ["学习", "教育", "培训", "书店"]),
        ]
        return clues.first { $0.1.contains(where: text.contains) }?.0
    }
}
