import Foundation
import GRDB

enum BudgetQueries {
    static func all(_ db: Database, today: String) throws -> [SpendingBudget] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT b.*, coalesce(root.name || ' / ', '') || c.name AS category_name,
                       p.name AS project_name, l.limit_minor AS temporary
                FROM budgets b
                LEFT JOIN categories c ON c.id=b.category_id
                LEFT JOIN categories root ON root.id=c.parent_id
                LEFT JOIN projects p ON p.id=b.project_id
                LEFT JOIN budget_period_limits l ON l.budget_id=b.id AND ? BETWEEN l.starts_on AND l.ends_on
                WHERE b.archived_at IS NULL ORDER BY b.rowid
                """, arguments: [today]
        ).map { row in
            let category = (row["category_id"] as String?).map { LedgerCategory(id: $0, path: row["category_name"]) }
            let project = (row["project_id"] as String?).map { LedgerProject(id: $0, name: row["project_name"]) }
            let cadence = try cycle(row)
            let start: String = row["starts_on"]
            let span = try cadence.period(on: max(start, today))
            return SpendingBudget(
                id: row["id"], cycle: cadence, scope: .init(category: category, project: project),
                period: span, standardFen: row["limit_minor"], temporaryFen: row["temporary"], revision: row["revision"]
            )
        }
    }

    private static func cycle(_ row: Row) throws -> BudgetCycle {
        let value: String = row["cycle"]
        let anchor: Int? = row["payday_day"]
        guard (value == "payday") == (anchor != nil) else { throw BudgetError.invalidPeriod }
        switch value {
        case "monthly": return .monthly
        case "weekly": return .weekly
        case "payday":
            guard let anchor, (1...31).contains(anchor) else { throw BudgetError.invalidPeriod }
            return .payday(anchor)
        case "custom": return .custom(row["starts_on"], row["ends_on"])
        default: throw BudgetError.invalidPeriod
        }
    }

    /// Only materialize a built-in category when the user saves the budget.
    /// Already stored categories are matched by ID, including their parent.
    static func resolve(_ scope: BudgetScope, in db: Database) throws -> BudgetScope {
        if let project = scope.project, try !LedgerStore.projects(db).contains(project) {
            throw BudgetError.invalidScope
        }
        guard let category = scope.category else { return scope }
        let stored = try ManualJournal.expenseCategories(db)
        if stored.contains(category) { return scope }
        guard category == BudgetScope.preset(category.path), EntryKind.expense.categories.contains(category.path)
        else { throw BudgetError.invalidScope }
        if let existing = stored.first(where: { $0.path == category.path }) {
            return .init(category: existing, project: scope.project)
        }
        let id = UUID().uuidString
        try db.execute(
            sql: "INSERT INTO categories(id,name,kind) VALUES (?,?,'expense')", arguments: [id, category.path])
        return .init(category: .init(id: id, path: category.path), project: scope.project)
    }

    static func validate(_ db: Database) throws {
        let bad = try Row.fetchOne(
            db,
            sql: """
                SELECT 1 FROM budgets b JOIN categories c ON c.id=b.category_id WHERE c.kind<>'expense'
                UNION ALL
                SELECT 1 FROM budget_period_limits l JOIN operations o ON o.id=l.operation_id
                WHERE o.actor<>'user' OR o.action<>'plan' OR NOT EXISTS (
                    SELECT 1 FROM change_log c WHERE c.operation_id=o.id AND c.entity='budgets'
                        AND c.entity_id=l.budget_id AND c.field='period.' || l.starts_on
                        AND c.new_value=CAST(l.limit_minor AS TEXT))
                LIMIT 1
                """)
        guard bad == nil else { throw BackupError.invalid }
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT b.*, l.starts_on AS override_start, l.ends_on AS override_end
                FROM budgets b LEFT JOIN budget_period_limits l ON l.budget_id=b.id
                """)
        for row in rows {
            let start: String = row["starts_on"]
            let end: String = row["ends_on"]
            guard let cadence = try? cycle(row),
                let first = try? cadence.period(on: start), first.start == start, first.end == end
            else { throw BackupError.invalid }
            if let date: String = row["override_start"] {
                guard date >= start, let period = try? cadence.period(on: date),
                    period.start == date, period.end == (row["override_end"] as String)
                else { throw BackupError.invalid }
            }
        }
    }
}
