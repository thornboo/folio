import Foundation
import GRDB

/// Usage is gross and follows the immutable import operation, even if the
/// transaction is later undone, refunded or detached from its source.
struct PostingHistory: Sendable {
    private(set) var usage = [String: PostingUsage]()
    private(set) var lastPosting: Int64 = 0

    init(_ db: Database, now: Int64) throws {
        let day = PostingUsage.startOfDay(now)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 28800) ?? .gmt
        let date = Date(timeIntervalSince1970: TimeInterval(now))
        guard let start = calendar.dateInterval(of: .month, for: date)?.start else { throw ImportError.stale }
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT h.new_value AS scope, o.created_at, e.amount_minor
                FROM change_log h JOIN operations o ON o.id=h.operation_id
                JOIN source_events e ON e.id=h.entity_id
                WHERE h.entity='source_events' AND h.field='standing_expense' AND o.created_at >= ?
                """, arguments: [Int64(start.timeIntervalSince1970)])
        for row in rows {
            let time: Int64 = row["created_at"]
            lastPosting = max(lastPosting, time)
            guard let id: String = row["scope"], let amount: Int64 = row["amount_minor"], amount > 0
            else { throw LedgerError.inconsistentData }
            var used = usage[id] ?? PostingUsage()
            if time >= day { used.todayFen = try sumFen(used.todayFen, amount) }
            used.monthFen = try sumFen(used.monthFen, amount)
            usage[id] = used
        }
    }

    mutating func reserve(_ amount: Int64, under rule: StandingRule) -> ImportReason? {
        usage[rule.id, default: PostingUsage()].reserve(amount, under: rule.draft)
    }
}
