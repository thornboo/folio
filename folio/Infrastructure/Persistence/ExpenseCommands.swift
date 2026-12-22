import Foundation
import GRDB

extension LedgerStore {
    /// Replace the allocation as a unit. The payment and every imported
    /// source remain attached to the same immutable journal.
    func splitExpense(_ expense: LedgerEntry, parts: [ExpenseShareDraft], requestID: UUID = UUID()) async throws {
        guard (1...100).contains(parts.count), parts.allSatisfy({ $0.amountFen > 0 }),
            parts.count > 1 || parts.first?.kind != .personal,
            try parts.reduce(Int64(0), { try sumFen($0, $1.amountFen) }) == expense.amountFen
        else { throw ExpenseError.invalidTotal }
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            var values: [String?] = [expense.id, expense.splitID, String(expense.refundedFen)]
            for part in parts {
                values += [
                    part.kind.rawValue, cleaned(part.name), String(part.amountFen), part.category?.id,
                    part.project?.id, part.dueOn,
                ]
            }
            guard try command.beginPlanChange(db, field: "splitExpense", values: values, action: "edit") else { return }
            let current = try ExpenseQueries.current(db, expense)
            guard !current.fundLinked, current.linkedWish == nil else { throw ExpenseError.linked }
            try command.retireSplit(db, current)
            try db.execute(
                sql: "INSERT INTO expense_splits(id,expense_id) VALUES (?,?)", arguments: [command.id, expense.id])
            for (ordinal, part) in parts.enumerated() {
                let name = cleaned(part.name) ?? ""
                guard !name.contains("\0") else { throw ExpenseError.invalidPart }
                if part.kind == .personal {
                    guard part.dueOn == nil else { throw ExpenseError.invalidPart }
                } else {
                    guard !name.isEmpty, part.category == nil, part.project == nil else {
                        throw ExpenseError.invalidPart
                    }
                    if let day = part.dueOn {
                        guard day >= current.businessDay, CreditCycle.date(day, timeZone: .gmt) != nil
                        else { throw ExpenseError.invalidPart }
                    }
                }
                let scope = try BudgetQueries.resolve(.init(category: part.category, project: part.project), in: db)
                try db.execute(
                    sql: """
                        INSERT INTO expense_parts(id,split_id,ordinal,kind,name,amount_minor,category_id,project_id,due_on)
                        VALUES (?,?,?,?,?,?,?,?,?)
                        """,
                    arguments: [
                        "\(command.id).\(ordinal)", command.id, ordinal, part.kind.rawValue, name, part.amountFen,
                        scope.category?.id, scope.project?.id, part.dueOn,
                    ])
            }
            if current.refundedFen > 0 {
                try db.execute(
                    sql: """
                        INSERT INTO expense_refund_parts(refund_id,part_id,amount_minor)
                        SELECT refund_id,part_id,amount_minor FROM v_initial_expense_refunds WHERE split_id=?
                        """, arguments: [command.id])
            }
            try command.log(
                db, entity: "expense_splits", key: expense.id, field: "active", old: expense.splitID, new: command.id)
        }
    }

    func clearExpenseSplit(_ expense: LedgerEntry, requestID: UUID = UUID()) async throws {
        guard let splitID = expense.splitID else { throw ExpenseError.stale }
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            guard try command.beginPlanChange(db, field: "clearSplit", values: [expense.id, splitID], action: "edit")
            else { return }
            let current = try ExpenseQueries.current(db, expense)
            try command.retireSplit(db, current)
            try command.log(db, entity: "expense_splits", key: expense.id, field: "active", old: splitID, new: nil)
            _ = try ManualJournal.spending(db, on: current.businessDay)
        }
    }

    /// Only a review group is created. Different payment dates and amounts
    /// still contribute to the correct daily total and budget period.
    @discardableResult
    func mergeExpenses(_ entries: [LedgerEntry], name: String, requestID: UUID = UUID()) async throws -> String {
        guard let name = cleaned(name), !name.contains("\0"), (2...100).contains(entries.count),
            Set(entries.map(\.id)).count == entries.count
        else { throw ExpenseError.invalidGroup }
        let command = try LedgerCommand(requestID, date: Date())
        return try await queue.write { db in
            let keys = entries.map(\.id).sorted()
            guard try command.beginPlanChange(db, field: "mergeExpenses", values: [name] + keys, action: "edit") else {
                return command.id
            }
            try db.execute(sql: "INSERT INTO expense_groups(id,name) VALUES (?,?)", arguments: [command.id, name])
            var total: Int64 = 0
            for entry in entries {
                let current = try ExpenseQueries.current(db, entry)
                guard current.mergeID == nil else { throw ExpenseError.invalidGroup }
                total = try sumFen(total, current.amountFen)
                try db.execute(
                    sql: "INSERT INTO expense_group_items(group_id,expense_id) VALUES (?,?)",
                    arguments: [command.id, entry.id])
            }
            return command.id
        }
    }

    func unmergeExpenses(_ entry: LedgerEntry, requestID: UUID = UUID()) async throws {
        guard let group = entry.mergeID else { throw ExpenseError.stale }
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            guard try command.beginPlanChange(db, field: "unmergeExpenses", values: [group], action: "edit") else {
                return
            }
            try db.execute(
                sql: "UPDATE expense_groups SET unmerged_by=? WHERE id=? AND unmerged_by IS NULL",
                arguments: [command.id, group])
            guard db.changesCount == 1 else { throw ExpenseError.stale }
        }
    }
}

extension LedgerCommand {
    fileprivate func retireSplit(_ db: Database, _ entry: LedgerEntry) throws {
        guard let split = entry.splitID else { return }
        guard !entry.hasClaimActivity else { throw ExpenseError.hasReceipts }
        try db.execute(
            sql: "UPDATE expense_splits SET retired_by=? WHERE id=? AND retired_by IS NULL", arguments: [id, split])
        guard db.changesCount == 1 else { throw ExpenseError.stale }
    }
}
