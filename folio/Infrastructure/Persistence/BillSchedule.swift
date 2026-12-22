import Foundation
import GRDB

extension PlanningQueries {
    /// Include all overdue bills plus the first open occurrence beyond the cutoff for each series.
    /// Merely viewing a plan never writes a row, even when many months have elapsed.
    static func outstandingBills(_ db: Database, before cutoff: String) throws -> [PlannedBill] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT *, (settled_by IS NULL AND cancelled_at IS NULL AND id NOT IN (
                    SELECT bill_id FROM v_fund_progress WHERE bill_id IS NOT NULL AND is_open=1
                )) AS pending
                FROM cash_commitments
                WHERE direction='out' AND (monthly_day IS NOT NULL OR series_id IS NOT NULL
                    OR (settled_by IS NULL AND cancelled_at IS NULL))
                """)
        var children: [String: [String: Row]] = [:]
        var roots: [Row] = []
        for row in rows {
            if let series: String = row["series_id"] {
                children[series, default: [:]][row["due_on"]] = row
            } else {
                roots.append(row)
            }
        }
        var result: [PlannedBill] = []
        for root in roots {
            let id: String = root["id"]
            let first: String = root["due_on"]
            let day: Int? = root["monthly_day"]
            let unit: String? = root["repeat_unit"]
            let recurrence = unit.flatMap(PlanRecurrence.init(rawValue:)) ?? (day == nil ? .once : .monthly)
            let end: String? = root["stop_before"]
            var due = first
            while end.map({ due < $0 }) ?? true {
                let row = due == first ? root : children[id]?[due]
                let pending: Bool = row?["pending"] ?? true
                if pending {
                    let occurrence: String = row?["id"] ?? "\(id):\(due)"
                    let source = row ?? root
                    result.append(
                        PlannedBill(
                            id: occurrence, name: source["name"], amountFen: source["amount_minor"],
                            dueOn: due, accountID: source["account_id"], monthlyDay: day,
                            seriesID: day == nil ? nil : id, recurrence: recurrence))
                    if due >= cutoff { break }
                }
                guard let day, let next = recurrence.next(after: due, anchorDay: day), next > due else { break }
                due = next
            }
        }
        return result.sorted { ($0.dueOn, $0.name, $0.id) < ($1.dueOn, $1.name, $1.id) }
    }
}
