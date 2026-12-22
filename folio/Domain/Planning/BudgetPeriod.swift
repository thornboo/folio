import Foundation

/// Business-day labels use the same fixed calendar as credit statements and cash planning.
struct BudgetPeriod: Equatable, Sendable {
    let start: String
    let end: String
    let days: Int

    static let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = .gmt
        return value
    }()

    init(_ start: String, _ end: String) throws {
        guard let first = CreditCycle.date(start, timeZone: .gmt), let last = CreditCycle.date(end, timeZone: .gmt),
            let distance = Self.calendar.dateComponents([.day], from: first, to: last).day, distance >= 0
        else { throw BudgetError.invalidPeriod }
        self.start = start
        self.end = end
        days = distance + 1
    }

    func elapsed(on day: String) throws -> Int {
        if day < start { return 0 }
        if day >= end { return days }
        return try BudgetPeriod(start, day).days
    }

    static func offset(_ date: Date, _ days: Int) throws -> String {
        guard let adjusted = calendar.date(byAdding: .day, value: days, to: date),
            calendar.component(.era, from: adjusted) == 1
        else { throw BudgetError.invalidPeriod }
        let value = BusinessDay.local(adjusted, timeZone: .gmt)
        guard value.utf8.count == 10 else { throw BudgetError.invalidPeriod }
        return value
    }
}

enum BudgetCycle: Equatable, Sendable {
    case weekly, monthly
    case payday(Int)
    case custom(String, String)

    var title: String {
        switch self {
        case .weekly: "每周"
        case .monthly: "月度"
        case .payday: "发薪周期"
        case .custom: "自定义"
        }
    }

    var unit: String {
        switch self {
        case .weekly: "weekly"
        case .monthly: "monthly"
        case .payday: "payday"
        case .custom: "custom"
        }
    }

    var payday: Int? {
        if case .payday(let day) = self { return day }
        return nil
    }

    func period(on today: String) throws -> BudgetPeriod {
        let calendar = BudgetPeriod.calendar
        guard let date = CreditCycle.date(today, timeZone: .gmt) else { throw BudgetError.invalidPeriod }
        switch self {
        case .weekly:
            let sinceMonday = (calendar.component(.weekday, from: date) + 5) % 7
            return try .init(BudgetPeriod.offset(date, -sinceMonday), BudgetPeriod.offset(date, 6 - sinceMonday))
        case .monthly, .payday:
            let day = payday ?? 1
            guard let month = calendar.dateInterval(of: .month, for: date)?.start,
                let previous = calendar.date(byAdding: .month, value: -1, to: month),
                let thisStart = CreditCycle.closingDay(
                    for: BusinessDay.local(month, timeZone: .gmt), statementDay: day),
                let priorStart = CreditCycle.closingDay(
                    for: BusinessDay.local(previous, timeZone: .gmt), statementDay: day),
                let next = PlanningWindow.nextMonthly(after: today, day: day),
                let boundary = CreditCycle.date(next, timeZone: .gmt)
            else { throw BudgetError.invalidPeriod }
            return try .init(thisStart <= today ? thisStart : priorStart, BudgetPeriod.offset(boundary, -1))
        case .custom(let from, let through):
            return try .init(from, through)
        }
    }
}

enum BudgetError: LocalizedError {
    case invalidPeriod, invalidAmount, invalidScope, duplicate, stale, unavailable

    var errorDescription: String? {
        switch self {
        case .invalidPeriod: "请检查预算的起止日期或发薪日。"
        case .invalidAmount: "请填写大于零的预算金额。"
        case .invalidScope: "分类或项目已变化，请重新选择。"
        case .duplicate: "同一范围和周期已有预算，请直接修改该预算。"
        case .stale: "账本、预算或日期已变化，请刷新后重新核对。"
        case .unavailable: "暂时无法计算预算，请核对账本和金额。"
        }
    }
}
