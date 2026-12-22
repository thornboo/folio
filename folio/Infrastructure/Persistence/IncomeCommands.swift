import Foundation
import GRDB

extension LedgerStore {
    @discardableResult
    func addIncomePlan(
        name: String, amountFen: Int64, firstDueOn: String, accountID: String? = nil,
        kind: PlannedIncomeKind = .salary, recurrence: PlanRecurrence = .monthly, isVariable: Bool = false,
        requestID: UUID = UUID()
    ) async throws -> String {
        guard let name = cleaned(name) else { throw LedgerError.invalidName }
        guard amountFen > 0 else { throw PlanningError.invalidAmount }
        guard CreditCycle.date(firstDueOn, timeZone: .gmt) != nil else { throw PlanningError.invalidDate }
        let command = try LedgerCommand(requestID, date: Date())
        return try await queue.write { db in
            let values: [String?] = [
                name, String(amountFen), firstDueOn, accountID, kind.rawValue, recurrence.rawValue, String(isVariable),
            ]
            guard try command.beginPlanChange(db, field: "addIncome", values: values) else { return command.id }
            if let accountID { try command.checkAccount(accountID, in: db) }
            try db.execute(
                sql: """
                    INSERT INTO income_plans(id,name,account_id,kind,amount_minor,first_due_on,recurrence,is_variable)
                    VALUES (?,?,?,?,?,?,?,?)
                    """,
                arguments: [
                    command.id, name, accountID, kind.rawValue, amountFen, firstDueOn,
                    recurrence.rawValue, isVariable,
                ])
            try PlanningQueries.checkScheduleSize(db)
            return command.id
        }
    }

    /// Only this explicit confirmation creates a real journal. Amount and account
    /// may differ from the estimate and do not rewrite future occurrences.
    @discardableResult
    func receiveIncome(
        _ income: PlannedIncome, into accountID: String, amountFen: Int64, requestID: UUID = UUID(), date: Date? = nil
    ) async throws -> String {
        let command = try LedgerCommand(requestID, date: date ?? Date())
        guard amountFen > 0 else { throw PlanningError.invalidAmount }
        return try await queue.write { db in
            if try command.alreadyApplied(db) {
                guard
                    try Bool.fetchOne(
                        db,
                        sql: """
                            SELECT EXISTS (
                                SELECT 1 FROM income_occurrences i JOIN transactions t ON t.id=i.id AND t.id=i.transaction_id
                                JOIN postings p ON p.transaction_id=t.id AND p.amount_minor>0
                                WHERE i.id=? AND i.plan_id=? AND i.due_on=? AND p.account_id=? AND p.amount_minor=?
                                  AND (? OR t.occurred_at=?)
                            )
                            """,
                        arguments: [
                            command.id, income.planID, income.dueOn, accountID, amountFen, date == nil, command.seconds,
                        ]) == true
                else { throw LedgerError.mismatchedRetry }
                return command.id
            }
            try command.checkIncome(db, income: income)
            try Self.postEntry(
                db, command: command,
                input: .init(
                    kind: .income, amountFen: amountFen, accountID: accountID, memo: income.name,
                    category: income.kind.title))
            try command.handleIncome(db, income: income, transaction: command.id)
            return command.id
        }
    }

    func linkIncome(_ income: PlannedIncome, to entryID: String, requestID: UUID = UUID()) async throws {
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            guard try command.beginPlanChange(db, field: "linkIncome", values: [income.id, entryID]) else { return }
            try command.checkIncome(db, income: income)
            guard try ManualJournal.entries(db, id: entryID).first?.canLinkIncome == true else {
                throw IncomePlanError.invalidReceipt
            }
            try command.handleIncome(db, income: income, transaction: entryID)
        }
    }

    func unlinkIncome(id: String, from entryID: String, requestID: UUID = UUID()) async throws {
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            guard try command.beginPlanChange(db, field: "unlinkIncome", values: [id, entryID]) else { return }
            try command.reopenIncome(db, linkID: id, entryID: entryID)
        }
    }

    func cancelIncome(_ income: PlannedIncome, stopRepeating: Bool = false, requestID: UUID = UUID()) async throws {
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            guard
                try command.beginPlanChange(
                    db, field: "cancelIncome", values: [income.id, String(stopRepeating)])
            else { return }
            try command.checkIncome(db, income: income)
            if stopRepeating {
                guard income.recurrence != .once else { throw IncomePlanError.stale }
                try db.execute(
                    sql: "UPDATE income_plans SET stop_before=? WHERE id=?", arguments: [income.dueOn, income.planID])
                try command.log(
                    db, entity: "income_plans", key: income.planID, field: "stop_before", new: income.dueOn)
            } else {
                try command.handleIncome(db, income: income, transaction: nil)
            }
        }
    }
}

extension LedgerCommand {
    fileprivate func checkIncome(_ db: Database, income: PlannedIncome) throws {
        guard CreditCycle.date(income.dueOn, timeZone: .gmt) != nil,
            try PlanningQueries.incomes(db, before: income.dueOn, entries: ManualJournal.entries(db)).contains(income)
        else { throw IncomePlanError.stale }
    }

    fileprivate func handleIncome(_ db: Database, income: PlannedIncome, transaction: String?) throws {
        try db.execute(
            sql: "INSERT INTO income_occurrences(id,plan_id,due_on,transaction_id) VALUES (?,?,?,?)",
            arguments: [id, income.planID, income.dueOn, transaction])
    }

    func reopenIncome(_ db: Database, linkID: String, entryID: String) throws {
        try db.execute(
            sql: """
                UPDATE income_occurrences SET reopened_by=?
                WHERE id=? AND transaction_id=? AND reopened_by IS NULL
                """, arguments: [id, linkID, entryID])
        guard db.changesCount == 1 else { throw IncomePlanError.stale }
    }
}
