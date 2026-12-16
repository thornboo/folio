import Foundation
import GRDB

enum SavingsQueries {
    static func total(_ db: Database) throws -> Int64 {
        try Int64.fetchOne(db, sql: "SELECT sum(reserved_minor) FROM v_savings_positions") ?? 0
    }

    static func account(_ db: Database, id: String, day: String) throws -> LedgerAccount {
        guard let account = try LedgerStore.cashAccounts(db, matching: id).first, account.openingDay <= day else {
            throw LedgerError.invalidAccount
        }
        return account
    }

    static func reserved(_ db: Database, id: String) throws -> Int64 {
        try Int64.fetchOne(
            db, sql: "SELECT sum(reserved_minor) FROM v_savings_positions WHERE account_id=?", arguments: [id]) ?? 0
    }

    static func room(_ db: Database, id: String, day: String) throws -> Int64 {
        let available = try account(db, id: id, day: day).availableToPayFen
        return try max(0, available - reserved(db, id: id))
    }

    static func book(
        _ db: Database, today: String, entries: [LedgerEntry], accounts: [LedgerAccount], hasPending: Bool
    ) throws -> SavingsBook {
        try SavingsBook(
            goals: goals(db, today: today), today: today, entries: entries, accounts: accounts, hasPending: hasPending)
    }

    /// Confirmations, including backfilled transfers, belong to the month in which the user saved the money.
    static func goals(_ db: Database, today: String, id: String? = nil) throws -> [SavingsGoal] {
        let changes = try Row.fetchAll(
            db,
            sql: """
                SELECT * FROM savings_events WHERE ? IS NULL OR goal_id=? ORDER BY rowid
                """, arguments: [id, id])
        var events = [String: [SavingsEvent]]()
        for row in changes {
            guard let kind = SavingsEvent.Kind(rawValue: row["kind"]) else { throw LedgerError.inconsistentData }
            let undo: String? = row["unlinked_by"]
            let event = SavingsEvent(
                id: row["operation_id"], day: row["business_day"], kind: kind, accountID: row["account_id"],
                destinationID: row["destination_id"], transferID: row["transaction_id"],
                amountFen: row["amount_minor"], movedFen: row["moved_minor"], isUndone: undo != nil)
            events[row["goal_id"], default: []].append(event)
        }
        let rows = try Row.fetchAll(
            db, sql: "SELECT * FROM savings_goals WHERE ? IS NULL OR id=? ORDER BY rowid DESC", arguments: [id, id])
        let month = today.prefix(7)
        return try rows.map { row in
            let key: String = row["id"]
            let draft = try SavingsDraft(
                name: row["name"], targetFen: row["target_minor"], targetDay: row["target_on"],
                monthlyFen: row["monthly_minor"], incomePercent: row["income_percent"], paused: row["paused"]
            ).validated()
            let history = events[key] ?? []
            var positions = [String: Int64]()
            var net: Int64 = 0
            for event in history where !event.isUndone {
                try event.apply(to: &positions)
                if event.day.hasPrefix(month) && event.day <= today {
                    net = try SavingsBook.add(net, event.changeFen)
                }
            }
            let reserved = try positions.values.reduce(0) { try sumFen($0, $1) }
            guard reserved <= (draft.targetFen ?? .max) else { throw LedgerError.inconsistentData }
            return SavingsGoal(
                id: key, draft: draft, revision: row["revision"], reservedFen: reserved, monthlyNetFen: net,
                positions: positions.filter { $0.value > 0 }, events: history.reversed())
        }
    }

    static func check(_ goal: SavingsGoal, in db: Database, today: String) throws -> SavingsGoal {
        guard let latest = try goals(db, today: today, id: goal.id).first,
            latest.revision == goal.revision, latest.draft == goal.draft, latest.positions == goal.positions
        else { throw SavingsError.stale }
        return latest
    }
}
