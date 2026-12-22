import Foundation

/// One linked journal is one purchase, however many providers reported it.
struct SmallSpending: Sendable {
    struct Group: Identifiable, Sendable {
        let id: String
        var entries: [LedgerEntry] = []
        var totalFen: Int64 = 0
        var isCategory = false

        var activeDays: Int { Set(entries.map(\.businessDay)).count }
        var averageTicketFen: Int64? { entries.isEmpty ? nil : totalFen / Int64(entries.count) }

        func amountFen(for entry: LedgerEntry) -> Int64 {
            isCategory ? entry.categoryTotals(primary: true)[id, default: 0] : entry.expenseFen
        }

        func share(of total: Int64) -> Double {
            total > 0 ? Double(totalFen) / Double(total) : 0
        }
    }

    static let defaultLimit = 3000
    let all: Group
    var entries: [LedgerEntry] { all.entries }
    var totalFen: Int64 { all.totalFen }
    let groups: [Group]
    let startDay: String

    /// Compute the second breakdown only when requested by the detail view.
    var categoryGroups: [Group] {
        Self.grouped(entries, byCategory: true)
    }

    /// Test the original ticket price. A refund cannot turn a large purchase into a small one.
    static func includes(_ entry: LedgerEntry, limitFen: Int64) -> Bool {
        entry.kind == .expense && !entry.isReversed && entry.amountFen <= limitFen
            && entry.refundedFen >= 0 && entry.refundedFen < entry.amountFen && entry.expenseFen > 0
    }

    init(entries: [LedgerEntry], today: String, limitFen: Int64, todayOnly: Bool = false) throws {
        try self.init(entries: entries, today: today, limitFen: limitFen, days: todayOnly ? 1 : 30)
    }

    init(entries: [LedgerEntry], today: String, limitFen: Int64, days: Int) throws {
        guard limitFen > 0 else { throw LedgerError.invalidAmount }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard days > 0, let end = CreditCycle.date(today, timeZone: .gmt),
            let start = calendar.date(byAdding: .day, value: 1 - days, to: end),
            calendar.component(.era, from: start) == 1, start <= end
        else { throw LedgerError.invalidDate }
        let firstDay = BusinessDay.local(start, timeZone: .gmt)
        startDay = firstDay

        let qualifying = entries.filter {
            Self.includes($0, limitFen: limitFen) && (firstDay...today).contains($0.businessDay)
        }
        let total = try qualifying.reduce(Int64(0)) { try sumFen($0, $1.expenseFen) }
        all = Group(id: "", entries: qualifying, totalFen: total)
        groups = Self.grouped(qualifying, byCategory: false)
    }

    private static func grouped(_ entries: [LedgerEntry], byCategory: Bool) -> [Group] {
        var positions: [String: Int] = [:]
        var result: [Group] = []
        for entry in entries {
            func add(_ name: String, amount: Int64) {
                let index = positions[name] ?? result.count
                if index == result.count {
                    positions[name] = index
                    result.append(Group(id: name, isCategory: byCategory))
                }
                result[index].entries.append(entry)
                // Positive subtotals are bounded by the checked sum of all qualifying tickets.
                result[index].totalFen += amount
            }
            if byCategory {
                // Multiple portions of a single ticket can share a parent.
                for (name, amount) in entry.categoryTotals(primary: true).sorted(by: { $0.key < $1.key }) {
                    add(name, amount: amount)
                }
            } else {
                let merchant = entry.merchantName
                add(merchant == cleaned(entry.channel) ? "" : (merchant ?? ""), amount: entry.expenseFen)
            }
        }
        // Equal totals retain first appearance in the journal's newest-first ordering.
        return result.sorted { $0.totalFen > $1.totalFen }
    }
}
