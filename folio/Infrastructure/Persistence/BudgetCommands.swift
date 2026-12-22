import Foundation
import GRDB

extension LedgerStore {
    @discardableResult
    func addBudget(
        _ draft: BudgetDraft, expectedPeriod: BudgetPeriod? = nil, requestID: UUID = UUID(), date: Date = Date()
    ) async throws -> String {
        guard draft.limitFen > 0 else { throw BudgetError.invalidAmount }
        let command = try LedgerCommand(requestID, date: date)
        let span = try draft.cycle.period(on: command.day)
        if let expectedPeriod, span != expectedPeriod { throw BudgetError.stale }
        return try await queue.write { db in
            let values: [String?] = [
                draft.cycle.unit, draft.cycle.payday.map(String.init), span.start, span.end,
                draft.scope.category?.id, draft.scope.project?.id, String(draft.limitFen),
            ]
            guard try command.beginPlanChange(db, field: "addBudget", values: values) else { return command.id }
            let scope = try BudgetQueries.resolve(draft.scope, in: db)
            let budgets = try BudgetQueries.all(db, today: command.day)
            guard !budgets.contains(where: { $0.cycle == draft.cycle && $0.scope == scope }) else {
                throw BudgetError.duplicate
            }
            try db.execute(
                sql: """
                    INSERT INTO budgets(id,starts_on,ends_on,limit_minor,category_id,project_id,cycle,payday_day)
                    VALUES (?,?,?,?,?,?,?,?)
                    """,
                arguments: [
                    command.id, span.start, span.end, draft.limitFen, scope.category?.id, scope.project?.id,
                    draft.cycle.unit, draft.cycle.payday,
                ])
            return command.id
        }
    }

    enum BudgetEdit: Sendable {
        case standard(Int64)
        case period(Int64)
        case accept(BudgetChange)
        case restore, archive
    }

    /// Confirmation changes a limit, never the journal. A proposal must still
    /// be reproducible from the ledger under the same write lock.
    func changeBudget(
        _ budget: SpendingBudget, edit: BudgetEdit, requestID: UUID = UUID(), date: Date = Date()
    ) async throws {
        let command = try LedgerCommand(requestID, date: date)
        let span = budget.period
        let operation: String
        let value: Int64?
        switch edit {
        case .standard(let amount): (operation, value) = ("standard", amount)
        case .period(let amount): (operation, value) = ("period", amount)
        case .accept(let change): (operation, value) = ("adjust", change.proposedFen)
        case .restore: (operation, value) = ("restore", nil)
        case .archive: (operation, value) = ("archive", nil)
        }
        if let value, value < 0 || (value == 0 && operation != "adjust") { throw BudgetError.invalidAmount }
        try await queue.write { db in
            let values: [String?] = [
                budget.id, String(budget.revision), operation, span.start, value.map(String.init),
            ]
            guard try command.beginPlanChange(db, field: "changeBudget", values: values) else { return }
            guard try BudgetQueries.all(db, today: command.day).contains(budget) else { throw BudgetError.stale }
            if case .accept(let proposal) = edit {
                let current = try BudgetReview(snapshot: Self.snapshot(db, on: date))
                guard proposal.id == budget.id, current.adjustments.contains(proposal) else { throw BudgetError.stale }
            }
            if operation != "archive" {
                guard command.day <= span.end else { throw BudgetError.stale }
                if operation != "standard", command.day < span.start { throw BudgetError.stale }
            }
            let temporary = operation == "period" || operation == "adjust"
            let standard = operation == "standard" ? value : nil
            let archive = operation == "archive" ? command.seconds : nil
            if temporary || operation == "restore" || standard != nil {
                try db.execute(
                    sql: "DELETE FROM budget_period_limits WHERE budget_id=? AND starts_on=?",
                    arguments: [budget.id, span.start])
                if temporary, let value, value != budget.standardFen {
                    try db.execute(
                        sql: """
                            INSERT INTO budget_period_limits(budget_id,starts_on,ends_on,limit_minor,operation_id)
                            VALUES (?,?,?,?,?)
                            """, arguments: [budget.id, span.start, span.end, value, command.id])
                }
                try command.log(
                    db, entity: "budgets", key: budget.id, field: "period." + span.start,
                    old: String(budget.limitFen), new: String(value ?? budget.standardFen))
            }
            try db.execute(
                sql: """
                    UPDATE budgets SET revision=revision+1, limit_minor=coalesce(?,limit_minor), archived_at=?
                    WHERE id=? AND revision=? AND archived_at IS NULL
                    """, arguments: [standard, archive, budget.id, budget.revision])
            guard db.changesCount == 1 else { throw BudgetError.stale }
        }
    }
}
