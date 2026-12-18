import Foundation

/// Inclusive local business-day labels. Calendar arithmetic uses GMT so a
/// daylight-saving transition cannot shift a statement boundary.
struct ReconciliationPeriod: Equatable, Hashable, Codable, Sendable {
    let start: String
    let end: String

    var label: String { start == end ? start : "\(start) 至 \(end)" }

    func contains(_ day: String) -> Bool {
        start <= day && day <= end && CreditCycle.date(day, timeZone: .gmt) != nil
    }
}

enum ReconciliationCadence: String, Codable, CaseIterable, Sendable {
    case off, weekly, monthly

    var title: String {
        switch self {
        case .off: "关闭"
        case .weekly: "每周"
        case .monthly: "每月"
        }
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.firstWeekday = 2
        return calendar
    }()

    private var unit: Calendar.Component { self == .weekly ? .weekOfYear : .month }

    private func period(containing date: Date) -> ReconciliationPeriod? {
        guard let interval = Self.calendar.dateInterval(of: unit, for: date),
            let last = Self.calendar.date(byAdding: .day, value: -1, to: interval.end),
            Self.calendar.component(.era, from: interval.start) == 1
        else { return nil }
        let start = BusinessDay.local(interval.start, timeZone: .gmt)
        let end = BusinessDay.local(last, timeZone: .gmt)
        guard start.utf8.count == 10, end.utf8.count == 10 else { return nil }
        return ReconciliationPeriod(start: start, end: end)
    }

    func lastClosed(on today: String) -> ReconciliationPeriod? {
        guard self != .off, let date = CreditCycle.date(today, timeZone: .gmt),
            let current = Self.calendar.dateInterval(of: unit, for: date),
            let previous = Self.calendar.date(byAdding: .day, value: -1, to: current.start)
        else { return nil }
        return period(containing: previous)
    }

    /// Catch up one full period at a time. A partial range or a different
    /// cadence cannot advance this schedule.
    func nextDue(on today: String, after completed: ReconciliationPeriod?) -> ReconciliationPeriod? {
        guard let latest = lastClosed(on: today) else { return nil }
        guard let completed, completed.end <= latest.end,
            let start = CreditCycle.date(completed.start, timeZone: .gmt),
            period(containing: start) == completed
        else { return latest }
        guard completed != latest, let next = Self.calendar.date(byAdding: unit, value: 1, to: start)
        else { return nil }
        return period(containing: next)
    }
}
