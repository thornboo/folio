import Foundation
import GRDB

extension LedgerStore {
    @discardableResult
    func addBill(
        name: String, amountFen: Int64, dueOn: String, accountID: String? = nil, monthlyDay: Int? = nil,
        recurrence: PlanRecurrence? = nil,
        requestID: UUID = UUID()
    ) async throws -> String {
        guard let name = cleaned(name) else { throw LedgerError.invalidName }
        guard amountFen > 0 else { throw PlanningError.invalidAmount }
        guard CreditCycle.date(dueOn, timeZone: .gmt) != nil else { throw PlanningError.invalidDate }
        let cadence = recurrence ?? (monthlyDay == nil ? .once : .monthly)
        guard cadence != .once || monthlyDay == nil else { throw PlanningError.invalidBill }
        let anchor = cadence == .once ? nil : monthlyDay ?? Int(dueOn.suffix(2))
        if let anchor {
            guard CreditCycle.closingDay(for: dueOn, statementDay: anchor, after: nil) == dueOn else {
                throw PlanningError.invalidDate
            }
        }
        let unit = cadence == .once || cadence == .monthly ? nil : cadence.rawValue
        let command = try LedgerCommand(requestID, date: Date())
        return try await queue.write { db in
            var fields: [String?] = [name, String(amountFen), dueOn, accountID, anchor.map(String.init)]
            if let unit { fields.append(unit) }
            guard try command.beginPlanChange(db, field: "addBill", values: fields) else { return command.id }
            try SubscriptionQueries.checkNewBill(
                db, name: name, amountFen: amountFen, accountID: accountID, dueOn: dueOn)
            try command.insertBill(
                db, name: name, amountFen: amountFen, dueOn: dueOn, accountID: accountID, anchor: anchor, unit: unit)
            return command.id
        }
    }

    /// Record a purchase the user has already made, then settle that occurrence in the same transaction.
    @discardableResult
    func payBill(_ bill: PlannedBill, from accountID: String, requestID: UUID = UUID(), date: Date? = nil) async throws
        -> String
    {
        try await record(
            .init(kind: .expense, amountFen: bill.amountFen, accountID: accountID, memo: bill.name),
            requestID: requestID, date: date, settling: bill)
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
            guard entry.linkedWish == nil else { throw WishError.linked }
            try command.settleBill(db, billID: bill.id, entryID: entryID)
        }
    }

    func unlinkBill(id: String, from entryID: String, requestID: UUID = UUID()) async throws {
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            guard try command.beginPlanChange(db, field: "unlinkBill", values: [id, entryID]) else { return }
            if try Bool.fetchOne(
                db, sql: "SELECT EXISTS(SELECT 1 FROM v_fund_progress WHERE bill_id=? AND settled_by=?)",
                arguments: [id, entryID]) == true
            {
                throw FundError.linkedEntry
            }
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
                try command.stopBillSeries(db, root: root, before: bill.dueOn)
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
    func insertBill(
        _ db: Database, name: String, amountFen: Int64, dueOn: String, accountID: String?, anchor: Int?, unit: String?
    ) throws {
        if let accountID { try checkAccount(accountID, in: db) }
        try db.execute(
            sql: """
                INSERT INTO cash_commitments(id,name,direction,amount_minor,due_on,account_id,monthly_day,repeat_unit)
                VALUES (?,?,'out',?,?,?,?,?)
                """, arguments: [id, name, amountFen, dueOn, accountID, anchor, unit])
        if anchor != nil { try PlanningQueries.checkScheduleSize(db) }
    }

    func stopBillSeries(_ db: Database, root: String, before day: String) throws {
        try db.execute(
            sql: "UPDATE cash_commitments SET stop_before=? WHERE id=? AND monthly_day IS NOT NULL",
            arguments: [day, root])
        guard db.changesCount == 1 else { throw PlanningError.staleBill }
        try log(db, entity: "cash_commitments", key: root, field: "stop_before", new: day)
    }

    /// Re-read the selected occurrence under the write lock. A stale sheet cannot pay a bill twice.
    func prepareBill(_ db: Database, bill: PlannedBill, materialize: Bool = true) throws {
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

    func settleBill(_ db: Database, billID: String, entryID: String) throws {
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
