import Foundation

/// Inclusive business dates. Keep the calendar unit so a rolling 30 days never
/// becomes a calendar month just because the boundaries happen to coincide.
struct QuestionPeriod: Sendable, Equatable {
    let start: String
    let end: String
    let label: String
    private let unit: Calendar.Component?

    func isSingleDay(_ day: String) -> Bool {
        unit == nil && start == day && end == day
    }

    init(start: String, end: String, label: String, unit: Calendar.Component? = nil) {
        self.start = start
        self.end = end
        self.label = label
        self.unit = unit
    }

    private enum Failure: FolioUserError {
        case invalid, ambiguous, future, tooLong

        var errorDescription: String? {
            switch self {
            case .invalid: "请检查日期或时间范围，例如「本月」或「3月1日至3月15日」。"
            case .ambiguous: "请指定一个时间段，例如「近 30 天」，或用「至」连接起止日期。"
            case .future: "只能查询今天及以前的账单。"
            case .tooLong: "一次最多查询 366 天的账单。"
            }
        }
    }

    private static let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = .gmt
        value.firstWeekday = 2
        return value
    }()

    private static func date(_ day: String) throws -> Date {
        guard let value = CreditCycle.date(day, timeZone: .gmt) else { throw Failure.invalid }
        return value
    }

    private static func day(_ date: Date) -> String {
        BusinessDay.local(date, timeZone: .gmt)
    }

    private static func move(_ date: Date, _ amount: Int, _ component: Calendar.Component = .day) throws -> Date {
        guard let result = calendar.date(byAdding: component, value: amount, to: date),
            calendar.component(.era, from: result) == 1
        else { throw Failure.invalid }
        return result
    }

    private static func range(
        _ start: Date, _ end: Date, today: Date, label: String? = nil, unit: Calendar.Component? = nil
    ) throws -> Self {
        guard end >= start else { throw Failure.invalid }
        guard end <= today else { throw Failure.future }
        guard let length = calendar.dateComponents([.day], from: start, to: end).day, length < 366 else {
            throw Failure.tooLong
        }
        let first = day(start)
        let last = day(end)
        let description = label ?? (first == last ? first : "\(first) 至 \(last)")
        return Self(start: first, end: last, label: description, unit: unit)
    }

    private static func natural(_ unit: Calendar.Component, on date: Date, today: Date, label: String) throws -> Self {
        guard let interval = calendar.dateInterval(of: unit, for: date) else { throw Failure.invalid }
        guard interval.start <= today else { throw Failure.future }
        let end = try min(today, move(interval.end, -1))
        return try range(interval.start, end, today: today, label: label, unit: unit)
    }

    func previous(today: String) throws -> QuestionPeriod {
        let now = try Self.date(today)
        let first = try Self.date(start)
        let last = try Self.date(end)
        _ = try Self.range(first, last, today: now)
        let dayBefore = try Self.move(first, -1)
        guard let unit else {
            guard let count = Self.calendar.dateComponents([.day], from: first, to: last).day else {
                throw Failure.invalid
            }
            return try Self.range(Self.move(dayBefore, -count), dayBefore, today: now)
        }
        let prior = try Self.move(first, -1, unit)
        // On the last day use the entire preceding period, including a longer
        // preceding month. Otherwise Calendar clamps e.g. March 30 to February 28.
        let complete = try Self.move(last, 1) == Self.move(first, 1, unit)
        let through = try complete ? dayBefore : Self.move(last, -1, unit)
        return try Self.range(prior, through, today: now, unit: unit)
    }

    private static func tokens(in question: String) throws -> (String, [NSTextCheckingResult]) {
        guard question.utf8.count <= 1024 else { throw Failure.invalid }
        let text = question.folding(options: .widthInsensitive, locale: nil).filter { !$0.isWhitespace }
        let n = "[0-9一二两三四五六七八九十百零]+"
        // Match complete time expressions only. Do not interpret a price, an
        // account suffix, 月供, 周转 or a bare number as a query period.
        let pattern = #"""
            (?x)
            (?:最近|过去|近)(?<count>\#(n))(?<unit>天|日|周|个?星期|个?月)
            | (?<iso>[0-9]+[-./][0-9]+[-./][0-9]+)
            | (?<relative>今天|今日|昨天|昨日|前天|前日)
            | (?<week>上个?|这个?|本)(?:星期|周)
            | (?:
                (?<year>今|去|[0-9]+)年(?:(?<ofyear>\#(n))月份?)?
                | (?<month>上个?|这个?|本|\#(n))月份?
              ) (?:(?<day>\#(n))[日号])?
            | (?<short>(?<=[至到~—-])\#(n))[日号]
            | (?<future>明天|后天|明日|明年|下个?(?:月|周|星期))
            | 上上个?(?:月|周|星期)|前[一二三四五六七八九十0-9]+天
            | (?:近|过去|最近)[-+0-9一二三四五六七八九十百千万零两几半.]+个?(?:天|周|月|年|季度)
            | (?:本|上|下|这)个?季度|[0-9]{4}[-/][0-9]+
            """#
        let lexer = try NSRegularExpression(pattern: pattern)
        let matches = lexer.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return (text, matches)
    }

    /// Call after parsing. Leave separators and the exact account or merchant
    /// spelling in place, including spaces outside a date such as "近 30 天".
    static func removingDates(from text: String) throws -> String {
        let (compact, matches) = try tokens(in: text)
        guard !matches.isEmpty else { return text }
        let positions = text.indices.filter { !text[$0].isWhitespace }
        guard positions.count == compact.count else { throw Failure.invalid }
        var result = ""
        var cursor = text.startIndex
        for match in matches {
            guard let span = Range(match.range, in: compact), !span.isEmpty else { throw Failure.invalid }
            let offset = compact.distance(from: compact.startIndex, to: span.lowerBound)
            result += text[cursor..<positions[offset]]
            cursor = text.index(after: positions[offset + compact[span].count - 1])
        }
        return result + text[cursor...]
    }

    static func parse(_ question: String, today: String) throws -> QuestionPeriod? {
        let now = try date(today)
        let (text, matches) = try tokens(in: question)
        guard let first = matches.first, let span = Range(first.range, in: text) else { return nil }
        let a = try resolve(first, in: text, today: now)
        let suffix = text[span.upperBound...]
        guard matches.count > 1 else {
            if ["至今", "到现在", "以来"].contains(where: suffix.hasPrefix) {
                if a.end == today { return a }
                return try range(date(a.start), now, today: now)
            }
            guard suffix.range(of: #"^(?:[至~—-]|到[0-9一二三四五六七八九十]|到$)"#, options: .regularExpression) == nil
            else { throw Failure.invalid }
            return a
        }
        guard matches.count == 2, let right = Range(matches[1].range, in: text),
            ["到", "至", "~", "—", "-"].contains(String(text[span.upperBound..<right.lowerBound]))
        else { throw Failure.ambiguous }
        let b = try resolve(matches[1], in: text, today: now, reference: date(a.start))
        return try range(date(a.start), date(b.end), today: now)
    }

    private static func resolve(
        _ match: NSTextCheckingResult, in text: String, today: Date, reference: Date? = nil
    ) throws -> Self {
        func field(_ name: String) -> String? {
            Range(match.range(withName: name), in: text).map { String(text[$0]) }
        }
        guard let span = Range(match.range, in: text) else { throw Failure.invalid }
        let label = String(text[span])
        let suffix = text[span.upperBound...]
        guard !["之前", "以前", "之后", "以后", "上旬", "中旬", "下旬", "底", "初", "末", "份"].contains(where: suffix.hasPrefix)
        else { throw Failure.invalid }
        if field("future") != nil { throw Failure.future }
        if let count = field("count"), let unit = field("unit") {
            let value = try number(count)
            let multiplier = unit.hasSuffix("月") ? 30 : (unit == "周" || unit.hasSuffix("星期") ? 7 : 1)
            guard value <= 366 / multiplier else { throw Failure.tooLong }
            let days = value * multiplier
            return try range(move(today, 1 - days), today, today: today, label: "近\(days)天")
        }
        if let relative = field("relative") {
            let offset = relative.first == "今" ? 0 : (relative.first == "昨" ? -1 : -2)
            let date = try move(today, offset)
            return try range(date, date, today: today, label: label)
        }
        if let week = field("week") {
            // A weekday is not a whole week. Keep ordinary questions such as
            // “上周一共花了多少” and “本周日均支出” intact.
            if suffix.range(of: #"^[一二三四五六日天](?![共笔元次常均])"#, options: .regularExpression) != nil {
                throw Failure.invalid
            }
            let earlier = week.first == "上"
            let date = try move(today, earlier ? -7 : 0)
            return try natural(.weekOfYear, on: date, today: today, label: earlier ? "上周" : "本周")
        }
        if let iso = field("iso") {
            let parts = iso.split { "-./".contains($0) }
            guard parts.count == 3, parts[0].count == 4, parts[1].count <= 2, parts[2].count <= 2,
                Set(iso.filter { !$0.isNumber }).count == 1
            else { throw Failure.invalid }
            let values = try parts.map { try number(String($0)) }
            let value = try date(String(format: "%04d-%02d-%02d", values[0], values[1], values[2]))
            return try range(value, value, today: today)
        }
        if let short = field("short"), let reference {
            let value = try date(String(day(reference).prefix(8)) + String(format: "%02d", number(short)))
            return try range(value, value, today: today)
        }
        var year = calendar.component(.year, from: reference ?? today)
        if let stated = field("year") {
            if stated == "今" || stated == "去" {
                year = calendar.component(.year, from: today) - (stated == "去" ? 1 : 0)
            } else {
                guard stated.count == 4 else { throw Failure.invalid }
                year = try number(stated)
            }
            if field("ofyear") == nil {
                guard field("day") == nil else { throw Failure.invalid }
                return try natural(.year, on: date(String(format: "%04d-01-01", year)), today: today, label: label)
            }
        }
        guard let term = field("month") ?? field("ofyear") else { throw Failure.invalid }
        let month: Int
        let name: String
        if ["上", "上个", "这", "这个", "本"].contains(term) {
            let earlier = term.first == "上"
            let value = try move(today, earlier ? -1 : 0, .month)
            year = calendar.component(.year, from: value)
            month = calendar.component(.month, from: value)
            name = earlier ? "上个月" : "本月"
        } else {
            month = try number(term)
            name = "\(year)年\(month)月"
        }
        let value = try date(String(format: "%04d-%02d-%02d", year, month, field("day").map(number) ?? 1))
        if field("day") != nil { return try range(value, value, today: today) }
        return try natural(.month, on: value, today: today, label: name)
    }

    private static func number(_ text: String) throws -> Int {
        let normalized = text.replacingOccurrences(of: "两", with: "二")
        guard let value = Int(text) ?? numerals[normalized], (1...9999).contains(value) else { throw Failure.invalid }
        return value
    }

    // Accept canonical numerals only (e.g. 十一, 一百零三); never guess a partial number.
    private static let numerals: [String: Int] = {
        let digits = Array("零一二三四五六七八九")
        var result: [String: Int] = [:]
        for value in 1...366 {
            let (hundreds, tens, ones) = (value / 100, value / 10 % 10, value % 10)
            var name = hundreds > 0 ? "\(digits[hundreds])百" : ""
            if tens > 0 {
                name += tens == 1 && hundreds == 0 ? "十" : "\(digits[tens])十"
            } else if hundreds > 0 && ones > 0 {
                name += "零"
            }
            if ones > 0 { name.append(digits[ones]) }
            result[name] = value
        }
        return result
    }()
}
