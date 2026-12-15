import Foundation

/// One linked journal is one purchase, however many providers reported it.
struct SmallSpending: Sendable {
    struct Group: Identifiable, Sendable {
        let id: String
        var entries: [LedgerEntry] = []
        var totalFen: Int64 = 0
    }

    static let defaultLimit = 3000
    let entries: [LedgerEntry]
    let totalFen: Int64
    let groups: [Group]
    let startDay: String

    init(entries: [LedgerEntry], today: String, limitFen: Int64, todayOnly: Bool = false) throws {
        guard limitFen > 0 else { throw LedgerError.invalidAmount }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let end = CreditCycle.date(today, timeZone: .gmt),
            let start = calendar.date(byAdding: .day, value: todayOnly ? 0 : -29, to: end)
        else { throw LedgerError.invalidDate }
        let firstDay = BusinessDay.local(start, timeZone: .gmt)
        startDay = firstDay

        // Test the original ticket price first. Partial refunds can't turn large purchases into small ones.
        let qualifying = entries.filter { entry in
            entry.kind == .expense && !entry.isReversed && entry.amountFen <= limitFen
                && entry.refundedFen < entry.amountFen && (firstDay...today).contains(entry.businessDay)
        }
        var sum: Int64 = 0
        var positions: [String: Int] = [:]
        var result: [Group] = []
        for entry in qualifying {
            let amount = entry.amountFen - entry.refundedFen
            sum = try sumFen(sum, amount)
            let name = entry.memo == entry.channel ? "" : (cleaned(entry.memo) ?? "")
            let index = positions[name] ?? result.count
            if index == result.count {
                positions[name] = index
                result.append(Group(id: name))
            }
            result[index].entries.append(entry)
            result[index].totalFen = try sumFen(result[index].totalFen, amount)
        }
        self.entries = qualifying
        totalFen = sum
        // Equal totals retain first appearance in the journal's newest-first ordering.
        groups = result.sorted { $0.totalFen > $1.totalFen }
    }
}
