import Foundation

enum CreditCycle {
    // Calendar-only calculations must not shift when the device changes time zone.
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    static func closingDay(
        for purchaseDay: String, statementDay: Int, after lastClosedDay: String? = nil
    ) -> String? {
        guard (1...31).contains(statementDay), var earliest = date(purchaseDay, timeZone: .gmt) else { return nil }
        if let lastClosedDay {
            guard let closed = date(lastClosedDay, timeZone: .gmt),
                let next = calendar.date(byAdding: .day, value: 1, to: closed)
            else { return nil }
            earliest = max(earliest, next)
        }

        // Start at day one so a February clamp never shifts March's configured day.
        guard let month = calendar.dateInterval(of: .month, for: earliest)?.start else { return nil }
        for offset in 0...1 {
            guard let first = calendar.date(byAdding: .month, value: offset, to: month),
                let end = calendar.range(of: .day, in: .month, for: first)?.last,
                let candidate = calendar.date(byAdding: .day, value: min(statementDay, end) - 1, to: first)
            else { return nil }
            if candidate >= earliest {
                let result = BusinessDay.local(candidate, timeZone: .gmt)
                return result.utf8.count == 10 ? result : nil
            }
        }
        return nil
    }

    static func dueDay(for closingDay: String, paymentDay: Int) -> String? {
        self.closingDay(for: closingDay, statementDay: paymentDay, after: closingDay)
    }

    static func date(_ day: String, timeZone: TimeZone = .current) -> Date? {
        guard day.utf8.count == 10 else { return nil }
        let parts = day.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, let year = Int(parts[0]), year > 0,
            let month = Int(parts[1]), let dayOfMonth = Int(parts[2])
        else { return nil }
        var local = calendar
        local.timeZone = timeZone
        let components = DateComponents(year: year, month: month, day: dayOfMonth)
        guard let result = local.date(from: components), BusinessDay.local(result, timeZone: timeZone) == day
        else { return nil }
        return local.startOfDay(for: result)
    }
}
