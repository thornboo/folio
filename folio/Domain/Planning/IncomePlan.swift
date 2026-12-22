import Foundation

enum PlanRecurrence: String, CaseIterable, Codable, Sendable {
    case once, weekly, monthly, quarterly, yearly

    var title: String {
        switch self {
        case .once: "仅一次"
        case .weekly: "每周"
        case .monthly: "每月"
        case .quarterly: "每季度"
        case .yearly: "每年"
        }
    }

    /// Step from the calendar month, keeping the original day after February
    /// or a 30-day month. Business dates must not drift at DST boundaries.
    func next(after day: String, anchorDay: Int) -> String? {
        guard self != .once, let date = CreditCycle.date(day, timeZone: .gmt) else { return nil }
        if self == .monthly { return PlanningWindow.nextMonthly(after: day, day: anchorDay) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        if self == .weekly {
            guard let next = calendar.date(byAdding: .day, value: 7, to: date) else { return nil }
            let result = BusinessDay.local(next, timeZone: .gmt)
            return result.utf8.count == 10 ? result : nil
        }
        let months = self == .quarterly ? 3 : 12
        guard let start = calendar.dateInterval(of: .month, for: date)?.start,
            let month = calendar.date(byAdding: .month, value: months, to: start)
        else { return nil }
        return CreditCycle.closingDay(for: BusinessDay.local(month, timeZone: .gmt), statementDay: anchorDay)
    }
}

enum PlannedIncomeKind: String, CaseIterable, Sendable {
    case salary, partTime, bonus, other

    var title: String {
        switch self {
        case .salary: "工资"
        case .partTime: "兼职"
        case .bonus: "奖金"
        case .other: "其他"
        }
    }
}

/// A due date is a forecast, never authority to move money. Each occurrence
/// has a stable ID even before the first user action materializes it.
struct PlannedIncome: Identifiable, Sendable, Equatable {
    let id: String
    let planID: String
    let name: String
    let dueOn: String
    let amountFen: Int64
    let accountID: String?
    let kind: PlannedIncomeKind
    let recurrence: PlanRecurrence
    let isVariable: Bool
    var candidateIDs: [String] = []

    func needsReview(on today: String) -> Bool {
        dueOn < today || !candidateIDs.isEmpty
    }
}

enum IncomePlanError: LocalizedError {
    case stale, invalidReceipt, linked, tooManyDates

    var errorDescription: String? {
        switch self {
        case .stale: "这期收入或候选流水已变化，请刷新后核对。"
        case .invalidReceipt: "请选择已到账、未撤销且未关联其他计划的收入流水。"
        case .linked: "这笔收入已关联收入计划，请先解除关联。"
        case .tooManyDates: "计划期次过多，请核对首次日期和重复周期。"
        }
    }
}
