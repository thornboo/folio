import Foundation

enum PlanningCadence: Equatable, Sendable {
    case rolling
    case monthly(Int)
    case once(String)
}

struct PlanningWindow: Equatable, Sendable {
    let today: String
    let endExclusive: String
    let days: Int
    let usesPayday: Bool
    let expiredPayday: Bool

    init?(today: String, cadence: PlanningCadence, rollingDays: Int = 30) {
        // Interpret local business-day labels on a fixed calendar, independent of DST.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let start = CreditCycle.date(today, timeZone: .gmt) else { return nil }

        let payday: Date?
        switch cadence {
        case .rolling:
            payday = nil
            expiredPayday = false
        case .monthly(let day):
            guard let next = Self.nextMonthly(after: today, day: day),
                let date = CreditCycle.date(next, timeZone: .gmt)
            else { return nil }
            payday = date
            expiredPayday = false
        case .once(let day):
            guard let date = CreditCycle.date(day, timeZone: .gmt) else { return nil }
            payday = date > start ? date : nil
            expiredPayday = payday == nil
        }

        guard let end = payday ?? calendar.date(byAdding: .day, value: rollingDays, to: start),
            let count = calendar.dateComponents([.day], from: start, to: end).day, count > 0
        else { return nil }
        let boundary = BusinessDay.local(end, timeZone: .gmt)
        guard boundary.utf8.count == 10 else { return nil }
        self.today = today
        endExclusive = boundary
        days = count
        usesPayday = payday != nil
    }

    /// Outstanding amounts due before today still need to be covered.
    func includes(_ day: String) -> Bool {
        day < endExclusive && CreditCycle.date(day, timeZone: .gmt) != nil
    }

    static func nextMonthly(after date: String, day: Int) -> String? {
        CreditCycle.dueDay(for: date, paymentDay: day)
    }
}
