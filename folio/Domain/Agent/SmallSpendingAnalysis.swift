import Foundation

/// Two adjacent, equal windows over the same journal and the same ticket limit.
struct SmallSpendingAnalysis: Sendable {
    struct Category: Identifiable, Sendable {
        let id: String
        let count: Int
        let totalFen: Int64
        let previousFen: Int64
        var changeFen: Int64 { totalFen - previousFen }
    }

    let current: SmallSpending
    let previous: SmallSpending
    let previousEndDay: String
    let limitFen: Int64
    let deltaFen: Int64
    let activeDays: Int
    let averageTicketFen: Int64?
    let leadingGroup: SmallSpending.Group?
    let frequentGroup: SmallSpending.Group?
    let categories: [Category]
    let isRising: Bool

    var leadingIncrease: Category? {
        guard previous.totalFen > 0, deltaFen > 0 else { return nil }
        return categories.max { $0.changeFen < $1.changeFen }
    }

    init(entries: [LedgerEntry], today: String, limitFen: Int64) throws {
        let current = try SmallSpending(entries: entries, today: today, limitFen: limitFen)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let start = CreditCycle.date(current.startDay, timeZone: .gmt),
            let end = calendar.date(byAdding: .day, value: -1, to: start)
        else { throw LedgerError.invalidDate }
        let previousEndDay = BusinessDay.local(end, timeZone: .gmt)
        let previous = try SmallSpending(entries: entries, today: previousEndDay, limitFen: limitFen)

        self.current = current
        self.previous = previous
        self.previousEndDay = previousEndDay
        self.limitFen = limitFen
        deltaFen = current.totalFen - previous.totalFen
        activeDays = Set(current.entries.map(\.businessDay)).count
        averageTicketFen = current.entries.isEmpty ? nil : current.totalFen / Int64(current.entries.count)
        leadingGroup = current.groups.first { !$0.id.isEmpty && $0.entries.count >= 2 }
        frequentGroup = current.groups.first { !$0.id.isEmpty && $0.entries.count >= 3 }

        func category(_ entry: LedgerEntry) -> String { cleaned(entry.primaryCategory) ?? "未分类" }
        var prior: [String: Int64] = [:]
        for entry in previous.entries {
            let key = category(entry)
            prior[key] = try sumFen(prior[key, default: 0], entry.amountFen - entry.refundedFen)
        }
        let grouped = Dictionary(grouping: current.entries, by: category)
        categories = try grouped.map { name, tickets in
            let net = try tickets.reduce(Int64(0)) { try sumFen($0, $1.amountFen - $1.refundedFen) }
            return Category(id: name, count: tickets.count, totalFen: net, previousFen: prior[name, default: 0])
        }.sorted { lhs, rhs in
            lhs.totalFen == rhs.totalFen ? lhs.id < rhs.id : lhs.totalFen > rhs.totalFen
        }

        // Round 20% up to a whole fen. Multiplying either total can overflow.
        let threshold = previous.totalFen / 5 + (previous.totalFen % 5 == 0 ? 0 : 1)
        isRising = current.entries.count >= 3 && previous.totalFen > 0 && deltaFen >= limitFen && deltaFen >= threshold
    }
}
