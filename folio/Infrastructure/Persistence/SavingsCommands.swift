import Foundation
import GRDB

extension LedgerStore {
    @discardableResult
    func addSavingsGoal(_ input: SavingsDraft, requestID: UUID = UUID()) async throws -> String {
        let draft = try input.validated()
        let command = try LedgerCommand(requestID, date: Date())
        return try await queue.write { db in
            guard try command.beginPlanChange(db, field: "addSavings", values: draft.fields) else { return command.id }
            try db.execute(
                sql: """
                    INSERT INTO savings_goals(id,name,target_minor,target_on,monthly_minor,income_percent,paused)
                    VALUES (?,?,?,?,?,?,?)
                    """,
                arguments: [
                    command.id, draft.name, draft.targetFen, draft.targetDay, draft.monthlyFen, draft.incomePercent,
                    draft.paused,
                ])
            return command.id
        }
    }

    func editSavingsGoal(_ goal: SavingsGoal, to input: SavingsDraft, requestID: UUID = UUID()) async throws {
        let draft = try input.validated()
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            guard try command.beginPlanChange(db, field: "editSavings", values: goal.identity + draft.fields) else {
                return
            }
            let latest = try SavingsQueries.check(goal, in: db, today: command.day)
            guard latest.reservedFen <= (draft.targetFen ?? .max) else { throw SavingsError.overTarget }
            try db.execute(
                sql: """
                    UPDATE savings_goals SET name=?,target_minor=?,target_on=?,monthly_minor=?,income_percent=?,
                                             paused=?,revision=revision+1 WHERE id=?
                    """,
                arguments: [
                    draft.name, draft.targetFen, draft.targetDay, draft.monthlyFen, draft.incomePercent, draft.paused,
                    goal.id,
                ])
            guard db.changesCount == 1 else { throw SavingsError.stale }
        }
    }

    /// Savings are confirmed locally. A bank journal is only ever referenced here, never posted again.
    func applySavings(
        _ movement: SavingsMovement, to goal: SavingsGoal, requestID: UUID = UUID(), date: Date? = nil,
        funding: FundingOffer? = nil
    ) async throws {
        let command = try LedgerCommand(requestID, date: date ?? Date())
        try await queue.write { db in
            guard
                try command.beginPlanChange(
                    db, field: "savings", values: goal.identity + movement.fields + [date == nil ? nil : command.day],
                    action: movement.action)
            else { return }
            let latest = try SavingsQueries.check(goal, in: db, today: command.day)
            if let funding {
                guard date == nil else { throw PlanningError.planChanged }
                try funding.check(savings: goal.id, movement: movement, in: Self.snapshot(db, on: Date()))
            }
            let event = try movement.event(in: db, command: command, goal: latest)
            try event.checkFunding(in: db, goal: latest)
            try db.execute(
                sql: """
                    INSERT INTO savings_events(operation_id,goal_id,business_day,kind,account_id,destination_id,
                                               transaction_id,amount_minor,moved_minor)
                    VALUES (?,?,?,?,?,?,?,?,?)
                    """,
                arguments: [
                    event.id, goal.id, event.day, event.kind.rawValue, event.accountID, event.destinationID,
                    event.transferID, event.amountFen, event.movedFen,
                ])
            try Self.bumpSavingsRevision(db, goalID: goal.id)
        }
    }

    func undoSavings(_ event: SavingsEvent, in goal: SavingsGoal, requestID: UUID = UUID()) async throws {
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            // Validate before claiming the unique undo operation, unless this is an exact retry.
            if try !command.alreadyApplied(db) {
                let latest = try SavingsQueries.check(goal, in: db, today: command.day)
                guard latest.canUndo(event) else { throw SavingsError.dependent }
            }
            guard
                try command.beginPlanChange(
                    db, field: "undoSavings", values: goal.identity + [event.id], action: "undo", undoOf: event.id)
            else { return }
            if event.kind == .withdraw {
                // The user may have put this money toward a different goal since releasing it.
                try event.checkRestoration(in: db, goal: goal, today: command.day)
            }
            try db.execute(
                sql: """
                    UPDATE savings_events SET unlinked_by=? WHERE operation_id=? AND goal_id=? AND unlinked_by IS NULL
                    """,
                arguments: [command.id, event.id, goal.id])
            guard db.changesCount == 1 else { throw SavingsError.stale }
            try Self.bumpSavingsRevision(db, goalID: goal.id)
        }
    }

    private static func bumpSavingsRevision(_ db: Database, goalID: String) throws {
        try db.execute(sql: "UPDATE savings_goals SET revision=revision+1 WHERE id=?", arguments: [goalID])
        guard db.changesCount == 1 else { throw SavingsError.stale }
        // Do not commit an event if the same balance query used by the next snapshot would overflow.
        _ = try SavingsQueries.total(db)
    }
}

extension SavingsDraft {
    fileprivate var fields: [String?] {
        [
            name, targetFen.map(String.init), targetDay, monthlyFen.map(String.init), incomePercent.map(String.init),
            String(paused),
        ]
    }
}

extension SavingsGoal {
    fileprivate var identity: [String?] { [id, String(revision)] }
}

extension SavingsMovement {
    fileprivate var action: String {
        switch self {
        case .reserve: "reserve"
        case .transfer: "plan"
        case .withdraw: "release"
        }
    }

    fileprivate var fields: [String?] {
        switch self {
        case .reserve(let account, let amount): ["reserve", account, String(amount)]
        case .transfer(let id, let amount, let moved): ["transfer", id, String(amount), String(moved)]
        case .withdraw(let account, let amount, let id): ["withdraw", account, String(amount), id]
        }
    }

    fileprivate func event(in db: Database, command: LedgerCommand, goal: SavingsGoal) throws -> SavingsEvent {
        func transfer(_ id: String, amount: Int64) throws -> (String, String, Int64) {
            guard amount > 0 else { throw SavingsError.invalidAmount }
            guard !goal.events.contains(where: { !$0.isUndone && $0.transferID == id }),
                let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT t.account_id, t.destination_id, t.amount_minor-coalesce((
                            SELECT sum(amount_minor) FROM savings_events
                            WHERE transaction_id=t.transaction_id AND unlinked_by IS NULL
                        ),0) AS remaining
                        FROM v_savings_transfers t JOIN transactions j ON j.id=t.transaction_id
                        WHERE t.transaction_id=? AND j.business_day<=?
                        """, arguments: [id, command.day]),
                let remaining: Int64 = row["remaining"], amount <= remaining
            else { throw SavingsError.invalidTransfer }
            return (row["account_id"], row["destination_id"], remaining)
        }
        switch self {
        case .reserve(let account, let amount):
            guard amount > 0 else { throw SavingsError.invalidAmount }
            return SavingsEvent(
                id: command.id, day: command.day, kind: .reserve, accountID: account, destinationID: nil,
                transferID: nil, amountFen: amount, movedFen: 0, isUndone: false)
        case .transfer(let entryID, let amount, let moved):
            let (source, destination, remaining) = try transfer(entryID, amount: amount)
            guard moved == min(goal.positions[source, default: 0], amount) else { throw SavingsError.allocationChanged }
            let account = try SavingsQueries.account(db, id: source, day: command.day)
            let limit = try SavingsBook.transferLimit(
                unassignedFen: remaining, source: account, reservedFen: SavingsQueries.reserved(db, id: source),
                goal: goal)
            guard amount <= limit else { throw SavingsError.otherSavings }
            return SavingsEvent(
                id: command.id, day: command.day, kind: .transfer, accountID: source, destinationID: destination,
                transferID: entryID, amountFen: amount, movedFen: moved, isUndone: false)
        case .withdraw(let account, let amount, let transferID):
            guard amount > 0 else { throw SavingsError.invalidAmount }
            guard amount <= goal.positions[account, default: 0] else { throw SavingsError.overReserved }
            var destination: String?
            if let transferID {
                let (source, target, _) = try transfer(transferID, amount: amount)
                guard source == account else { throw SavingsError.invalidTransfer }
                destination = target
            }
            return SavingsEvent(
                id: command.id, day: command.day, kind: .withdraw, accountID: account, destinationID: destination,
                transferID: transferID, amountFen: amount, movedFen: 0, isUndone: false)
        }
    }
}

extension SavingsEvent {
    fileprivate func checkFunding(in db: Database, goal: SavingsGoal) throws {
        guard kind != .withdraw else { return }
        let location = destinationID ?? accountID
        guard try amountFen <= SavingsQueries.room(db, id: location, day: day) else {
            throw SavingsError.insufficientBalance
        }
        guard changeFen > 0 else { return }
        guard changeFen <= (goal.draft.targetFen ?? .max) - goal.reservedFen else { throw SavingsError.overTarget }
        let plan = try PlanningQueries.plan(db, today: day)
        guard changeFen <= goal.maximumAddition(in: plan) else { throw SavingsError.insufficientRoom }
    }

    fileprivate func checkRestoration(in db: Database, goal: SavingsGoal, today: String) throws {
        let available = try SavingsQueries.room(db, id: accountID, day: today)
        if amountFen > available {
            // An actual return may have emptied the savings card. Its receipt must still be unclaimed.
            guard let destinationID,
                try amountFen - available <= SavingsQueries.room(db, id: destinationID, day: today)
            else { throw SavingsError.insufficientBalance }
        }
        let plan = try PlanningQueries.plan(db, today: today)
        guard amountFen <= goal.maximumAddition(in: plan) else { throw SavingsError.insufficientRoom }
    }
}
