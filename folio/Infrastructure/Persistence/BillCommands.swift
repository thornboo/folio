import Foundation
import GRDB

extension LedgerStore {
    @discardableResult
    func addBill(
        name: String, amountFen: Int64, dueOn: String, accountID: String? = nil, monthlyDay: Int? = nil,
        requestID: UUID = UUID()
    ) async throws -> String {
        guard let name = cleaned(name) else { throw LedgerError.invalidName }
        guard amountFen > 0 else { throw PlanningError.invalidAmount }
        guard CreditCycle.date(dueOn, timeZone: .gmt) != nil else { throw PlanningError.invalidDate }
        if let monthlyDay {
            guard CreditCycle.closingDay(for: dueOn, statementDay: monthlyDay, after: nil) == dueOn else {
                throw PlanningError.invalidDate
            }
        }
        let command = try LedgerCommand(requestID, date: Date())
        return try await queue.write { db in
            let fields = [name, String(amountFen), dueOn, accountID, monthlyDay.map(String.init)]
            guard try command.beginPlanChange(db, field: "addBill", values: fields) else { return command.id }
            if let accountID { try command.checkAccount(accountID, in: db) }
            try db.execute(
                sql: """
                    INSERT INTO cash_commitments(id,name,direction,amount_minor,due_on,account_id,monthly_day)
                    VALUES (?,?,'out',?,?,?,?)
                    """, arguments: [command.id, name, amountFen, dueOn, accountID, monthlyDay])
            return command.id
        }
    }

    /// Record a purchase the user has already made, then settle that occurrence in the same transaction.
    @discardableResult
    func payBill(_ bill: PlannedBill, from accountID: String, requestID: UUID = UUID(), date: Date? = nil) async throws
        -> String
    {
        let command = try LedgerCommand(requestID, date: date ?? Date())
        return try await queue.write { db in
            let fields = bill.requestFields + [accountID, date == nil ? nil : String(command.seconds)]
            guard try command.beginPlanChange(db, field: "payBill", values: fields, journal: true)
            else { return command.id }
            try command.prepareBill(db, bill: bill)
            let kind = try command.checkAccount(accountID, in: db, allowCredit: true)
            if !kind.isCredit {
                guard let account = try Self.cashAccounts(db, matching: accountID).first,
                    account.availableToPayFen >= bill.amountFen
                else { throw PlanningError.insufficientBalance }
            }
            try command.beginJournal(db, kind: "expense", memo: bill.name)
            try command.insertLine(db, account: accountID, amount: -bill.amountFen)
            try command.insertLine(db, account: counterpart(db, kind: .expense), amount: bill.amountFen)
            if kind.isCredit { try command.scheduleCredit(db, accountID: accountID, amount: bill.amountFen) }
            try command.post(db)
            if kind.isCredit { _ = try CreditQueries.account(accountID, in: db) }
            try command.settleBill(db, billID: bill.id, entryID: command.id)
            return command.id
        }
    }

    func linkBill(_ bill: PlannedBill, to entryID: String, requestID: UUID = UUID()) async throws {
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            guard try command.beginPlanChange(db, field: "linkBill", values: bill.requestFields + [entryID]) else {
                return
            }
            try command.prepareBill(db, bill: bill)
            guard let entry = try ManualJournal.entries(db, id: entryID).first, !entry.isReversed,
                entry.kind == .expense, entry.amountFen == bill.amountFen
            else { throw PlanningError.unmatchedExpense }
            try command.settleBill(db, billID: bill.id, entryID: entryID)
        }
    }

    func unlinkBill(id: String, from entryID: String, requestID: UUID = UUID()) async throws {
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            guard try command.beginPlanChange(db, field: "unlinkBill", values: [id, entryID]) else { return }
            try command.reopenBill(db, entryID: entryID, matching: id)
        }
    }

    func cancelBill(_ bill: PlannedBill, stopRepeating: Bool = false, requestID: UUID = UUID()) async throws {
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            guard
                try command.beginPlanChange(
                    db, field: "cancelBill", values: bill.requestFields + [String(stopRepeating)])
            else { return }
            try command.prepareBill(db, bill: bill, materialize: !stopRepeating)
            if stopRepeating {
                guard let root = bill.seriesID else { throw PlanningError.invalidBill }
                try db.execute(
                    sql: "UPDATE cash_commitments SET stop_before=? WHERE id=? AND monthly_day IS NOT NULL",
                    arguments: [bill.dueOn, root])
                try command.log(db, entity: "cash_commitments", key: root, field: "stop_before", new: bill.dueOn)
            } else {
                try db.execute(
                    sql: "UPDATE cash_commitments SET cancelled_at=? WHERE id=? AND settled_by IS NULL",
                    arguments: [command.seconds, bill.id])
                try command.log(
                    db, entity: "cash_commitments", key: bill.id, field: "cancelled_at", new: String(command.seconds))
            }
        }
    }
}

extension PlannedBill {
    fileprivate var requestFields: [String?] {
        [id, name, String(amountFen), dueOn, accountID, monthlyDay.map(String.init), seriesID]
    }
}

extension LedgerCommand {
    /// Re-read the selected occurrence under the write lock. A stale sheet cannot pay a bill twice.
    fileprivate func prepareBill(_ db: Database, bill: PlannedBill, materialize: Bool = true) throws {
        guard CreditCycle.date(bill.dueOn, timeZone: .gmt) != nil,
            try PlanningQueries.outstandingBills(db, before: bill.dueOn).contains(bill)
        else { throw PlanningError.staleBill }
        guard materialize, let root = bill.seriesID, root != bill.id else { return }
        try db.execute(
            sql: """
                INSERT INTO cash_commitments(id,name,direction,amount_minor,due_on,account_id,series_id)
                VALUES (?,?,'out',?,?,?,?)
                ON CONFLICT(series_id,due_on) WHERE series_id IS NOT NULL DO NOTHING
                """, arguments: [bill.id, bill.name, bill.amountFen, bill.dueOn, bill.accountID, root])
    }

    fileprivate func settleBill(_ db: Database, billID: String, entryID: String) throws {
        guard try Self.linkedBill(db, entryID: entryID) == nil else { throw PlanningError.linkedExpense }
        try db.execute(
            sql: """
                UPDATE cash_commitments SET settled_by=? WHERE id=? AND settled_by IS NULL AND cancelled_at IS NULL
                """, arguments: [entryID, billID])
        guard db.changesCount == 1 else { throw PlanningError.staleBill }
        try log(db, entity: "cash_commitments", key: billID, field: "settled_by", new: entryID)
    }

    private static func linkedBill(_ db: Database, entryID: String) throws -> String? {
        try String.fetchOne(
            db, sql: "SELECT id FROM cash_commitments WHERE direction='out' AND settled_by=?", arguments: [entryID])
    }

    func reopenBill(_ db: Database, entryID: String, matching target: String? = nil) throws {
        let ids = try String.fetchAll(
            db,
            sql: """
                SELECT id FROM cash_commitments WHERE settled_by=? AND direction='out' AND (? IS NULL OR id=?)
                """, arguments: [entryID, target, target])
        if target != nil && ids.isEmpty { throw PlanningError.staleBill }
        for bill in ids {
            try db.execute(sql: "UPDATE cash_commitments SET settled_by=NULL WHERE id=?", arguments: [bill])
            try log(db, entity: "cash_commitments", key: bill, field: "settled_by", old: entryID, new: nil)
        }
    }
}
