import Foundation
import GRDB

extension PlanningQueries {
    /// Bound expansion of recurring roots both when writing and when importing
    /// a backup. A weekly series can generate far more rows than a monthly one.
    static func checkScheduleSize(_ db: Database) throws {
        let budget = try Int.fetchOne(
            db,
            sql: """
                WITH roots(first_day,stop,unit) AS (
                    SELECT due_on,stop_before,coalesce(repeat_unit,'monthly')
                    FROM cash_commitments WHERE direction='out' AND monthly_day IS NOT NULL
                    UNION ALL
                    SELECT first_due_on,stop_before,recurrence FROM income_plans WHERE recurrence<>'once'
                ), bounds AS (
                    SELECT *, min(coalesce(stop,'9999-12-31'),date('now','+92 days')) AS last_day FROM roots
                )
                SELECT coalesce(sum(max(1, 2 + CASE unit WHEN 'weekly' THEN
                    CAST((julianday(last_day)-julianday(first_day))/7 AS INTEGER)
                    ELSE ((strftime('%Y',last_day)-strftime('%Y',first_day))*12
                        + strftime('%m',last_day)-strftime('%m',first_day)) /
                        CASE unit WHEN 'yearly' THEN 12 WHEN 'quarterly' THEN 3 ELSE 1 END
                    END)),0) FROM bounds
                """)
        guard let budget, budget <= 50_000 else { throw IncomePlanError.tooManyDates }
    }

    /// Expand plans only in memory. Include overdue receipts for review and the
    /// next open occurrence after the outlook so a series can still be stopped.
    static func incomes(_ db: Database, before cutoff: String, entries: [LedgerEntry]) throws -> [PlannedIncome] {
        let roots = try Row.fetchAll(db, sql: "SELECT * FROM income_plans")
        guard !roots.isEmpty else { return [] }
        let handled = try Set(
            String.fetchAll(
                db, sql: "SELECT plan_id || ':' || due_on FROM income_occurrences WHERE reopened_by IS NULL"))
        let posted = Dictionary(grouping: entries.filter(\.canLinkIncome), by: \.businessDay)
        var result: [PlannedIncome] = []
        for row in roots {
            let id: String = row["id"]
            let first: String = row["first_due_on"]
            let stop: String? = row["stop_before"]
            guard let anchor = Int(first.suffix(2)),
                let recurrence = PlanRecurrence(rawValue: row["recurrence"]),
                let kind = PlannedIncomeKind(rawValue: row["kind"])
            else { throw LedgerError.inconsistentData }
            var due = first
            while stop.map({ due < $0 }) ?? true {
                let occurrence = "\(id):\(due)"
                if !handled.contains(occurrence) {
                    var item = PlannedIncome(
                        id: occurrence, planID: id, name: row["name"], dueOn: due, amountFen: row["amount_minor"],
                        accountID: row["account_id"], kind: kind, recurrence: recurrence, isVariable: row["is_variable"]
                    )
                    if !posted.isEmpty { item.candidateIDs = try candidates(for: item, posted: posted) }
                    result.append(item)
                    if due >= cutoff { break }
                }
                guard let next = recurrence.next(after: due, anchorDay: anchor), next > due else { break }
                due = next
            }
        }
        return result.sorted { ($0.dueOn, $0.name, $0.id) < ($1.dueOn, $1.name, $1.id) }
    }

    /// A close date and amount are a reason to ask, never to auto-link. A
    /// matching payroll label can also catch a changed net wage.
    private static func candidates(for income: PlannedIncome, posted: [String: [LedgerEntry]]) throws -> [String] {
        guard let due = CreditCycle.date(income.dueOn, timeZone: .gmt) else { throw PlanningError.invalidDate }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        var result: [String] = []
        for offset in [0, -1, 1, -2, 2, -3, 3] {
            guard let date = calendar.date(byAdding: .day, value: offset, to: due),
                let entries = posted[BusinessDay.local(date, timeZone: .gmt)]
            else { continue }
            for entry in entries where income.accountID == nil || entry.draft.accountID == income.accountID {
                if entry.amountFen == income.amountFen || entry.memo == income.name
                    || (income.kind == .salary && entry.primaryCategory == income.kind.title)
                {
                    result.append(entry.id)
                }
            }
        }
        return result
    }
}
