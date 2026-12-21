import Foundation

/// Only explicit, whole-day export boundaries above the transaction header
/// qualify. An account title, a print date or days with no payments prove nothing.
enum StatementPeriodReader {
    static func read(_ preamble: ArraySlice<[String]>, lines: [StatementLine]) -> ReconciliationPeriod? {
        var start: String?
        var end: String?
        for row in preamble {
            guard row.reduce(0, { $0 + $1.utf8.count }) <= 2048 else { return nil }
            let text = (row.joined(separator: " ") as NSString).precomposedStringWithCompatibilityMapping
                .filter { !$0.isWhitespace && !"[]【】,，\u{feff}".contains($0) }
            if text.hasPrefix("交易类型:") || text.hasPrefix("筛选条件:") || text.hasPrefix("交易范围:") {
                guard ["全部", "全部交易", "所有交易", "不限", "无"].contains(String(text.dropFirst(5))) else { return nil }
                continue
            }
            let from = /(?:交易)?(?:起始|开始)(?:日期|时间|日):?/
            let to = /(?:交易)?(?:终止|结束|截止)(?:日期|时间|日):?/
            let period = /(?:交易时间范围|交易日期范围|账单周期|账单期间|账单时间范围|查询区间|交易区间|对账期间):?/
            let first = text.prefixMatch(of: from)
            let last = text.prefixMatch(of: to)
            guard let label = first ?? last ?? text.prefixMatch(of: period) else { continue }
            let value = text[label.range.upperBound...]
                .replacing(to, with: "至").replacingOccurrences(of: "年", with: "-")
                .replacingOccurrences(of: "月", with: "-").replacingOccurrences(of: "日", with: "")
                .replacingOccurrences(of: "/", with: "-")
            if last == nil,
                let pair = value.wholeMatch(
                    of:
                        /([0-9]{4}-[0-9]{1,2}-[0-9]{1,2})(?:00:00:00)?;?[至到~—-]([0-9]{4}-[0-9]{1,2}-[0-9]{1,2})(?:23:59:59)?/
                )
            {
                guard start == nil, end == nil else { return nil }
                start = day(pair.1)
                end = day(pair.2)
                guard start != nil, end != nil else { return nil }
            } else if first != nil, let match = value.wholeMatch(of: /([0-9]{4}-[0-9]{1,2}-[0-9]{1,2})(?:00:00:00)?/) {
                guard start == nil, let day = day(match.1) else { return nil }
                start = day
            } else if last != nil, let match = value.wholeMatch(of: /([0-9]{4}-[0-9]{1,2}-[0-9]{1,2})(?:23:59:59)?/) {
                guard end == nil, let day = day(match.1) else { return nil }
                end = day
            } else {
                return nil
            }
        }
        guard let start, let end, start <= end, lines.allSatisfy({ (start...end).contains($0.day) }) else { return nil }
        return ReconciliationPeriod(start: start, end: end)
    }

    private static func day(_ field: Substring) -> String? {
        guard let stamp = StatementValues.date(String(field), excel: false), stamp.dayOnly else { return nil }
        return BusinessDay.local(stamp.time)
    }
}
