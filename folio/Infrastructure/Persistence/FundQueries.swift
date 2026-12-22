import Foundation
import GRDB

enum FundQueries {
    static func items(_ db: Database, id: String? = nil) throws -> [FundItem] {
        var sql = """
            SELECT f.*,b.name AS bill_name FROM fund_items f LEFT JOIN cash_commitments b ON f.bill_id=b.id
            """
        var arguments = StatementArguments()
        if let id {
            sql += " WHERE f.id=?"
            arguments += [id]
        }
        let rows = try Row.fetchAll(db, sql: sql + " ORDER BY f.started_at DESC,f.id", arguments: arguments)
        guard !rows.isEmpty else { return [] }
        var events: [String: [FundEvent]] = [:]
        let history = """
            SELECT e.*, r.id IS NOT NULL AS reversed FROM fund_events e
            LEFT JOIN transactions r ON r.related_id=e.transaction_id AND r.kind='reversal' AND r.status='posted'
            WHERE e.item_id IN (SELECT id FROM (\(sql))) ORDER BY e.rowid
            """
        for row in try Row.fetchAll(db, sql: history, arguments: arguments) {
            guard let action = FundAction(rawValue: row["action"]) else { throw LedgerError.inconsistentData }
            events[row["item_id"], default: []].append(
                FundEvent(
                    id: row["id"], action: action, businessDay: row["business_day"], amountFen: row["amount_minor"],
                    transactionID: row["transaction_id"], automatic: row["automatic"], reversed: row["reversed"]))
        }
        return try rows.map { row in
            guard let kind = FundKind(rawValue: row["kind"]) else { throw LedgerError.inconsistentData }
            let seconds: Int64 = row["started_at"]
            return FundItem(
                id: row["id"], accountID: row["account_id"], kind: kind, merchant: row["merchant"],
                amountFen: row["amount_minor"], startedAt: Date(timeIntervalSince1970: TimeInterval(seconds)),
                businessDay: row["business_day"], expectedOn: row["expected_on"], expenseID: row["expense_id"],
                billID: row["bill_id"], billName: row["bill_name"],
                provider: (row["provider"] as String?).flatMap(StatementSource.init(rawValue:)),
                orderHash: row["order_hash"], events: events[row["id"]] ?? [])
        }
    }

    static func open(_ db: Database, id: String, on day: String) throws -> FundItem {
        guard let item = try items(db, id: id).first, item.isOpen else { throw FundError.invalidTransition }
        guard day >= item.businessDay else { throw LedgerError.invalidDate }
        return item
    }

    static func refundID(_ db: Database, expense: String) throws -> String? {
        try String.fetchOne(
            db, sql: "SELECT id FROM v_fund_progress WHERE expense_id=? AND is_open=1", arguments: [expense])
    }

    static func checkReference(
        _ db: Database, provider: StatementSource, hash: String, kind: FundKind
    ) throws {
        let conflict = try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS (
                    SELECT 1 FROM v_fund_progress WHERE provider=? AND order_hash=? AND (kind='refund')=?
                    AND (is_open=1 OR settled_minor>0)
                    UNION ALL
                    SELECT 1 FROM source_events WHERE provider=? AND external_id=? AND (event_type='refund')=?
                    AND source_scope IN (?,?) AND state='accepted'
                )
                """,
            arguments: [
                provider.rawValue, hash, kind == .refund, provider.rawValue, hash, kind == .refund,
                FamiliarMerchants.defaultScope, NoticeReceipt.scope,
            ])
        if conflict == true { throw FundError.conflictingOrder }
    }

    /// Release immediately before a final posting in the same write transaction.
    /// A failed posting rolls back the release too.
    static func release(_ db: Database, item: FundItem, at seconds: Int64, batch: ImportPostings? = nil) throws {
        guard item.kind.reservesFunds else { return }
        try db.execute(
            sql: "UPDATE holds SET ended_at=max(started_at,?) WHERE id=? AND ended_at IS NULL",
            arguments: [seconds, item.id])
        guard db.changesCount == 1 else { throw FundError.invalidTransition }
        batch?.resetCredit()
    }

    static func append(
        _ db: Database, item: FundItem, command: LedgerCommand, action: FundAction,
        amount: Int64 = 0, transaction: String? = nil, automatic: Bool = false, linkedExisting: Bool = false
    ) throws {
        // Automatic evidence matches bypass attachFund. Keep the evidence link independent of settlement.
        if automatic, linkedExisting, let transaction,
            try ManualJournal.entries(db, id: transaction).first?.hasExpenseArrangement != false
        {
            throw FundError.invalidSettlement
        }
        if let billID = item.billID, let transaction {
            guard item.amountFen == amount else { throw PlanningError.unmatchedExpense }
            try command.settleBill(db, billID: billID, entryID: transaction)
        }
        if let transaction, item.kind.reservesFunds {
            try db.execute(
                sql: "UPDATE holds SET settled_by=? WHERE id=? AND ended_at IS NOT NULL AND settled_by IS NULL",
                arguments: [transaction, item.id])
            guard db.changesCount == 1 else { throw FundError.invalidTransition }
        }
        try db.execute(
            sql: """
                INSERT INTO fund_events(id,item_id,action,occurred_at,business_day,amount_minor,transaction_id,
                                        automatic,linked_existing)
                VALUES (?,?,?,?,?,?,?,?,?)
                """,
            arguments: [
                command.id, item.id, action.rawValue, command.seconds, command.day, amount, transaction, automatic,
                linkedExisting,
            ])
    }

    /// An undo of an evidence link alone leaves the journal alive. Only a real
    /// reversal can restore the reservation or put the returned deposit back.
    static func reopen(_ db: Database, original: LedgerEntry, undo: LedgerCommand) throws {
        guard
            let event = try Row.fetchOne(
                db,
                sql:
                    "SELECT e.id,e.item_id,e.business_day,f.kind FROM fund_events e JOIN fund_items f ON f.id=e.item_id WHERE e.transaction_id=?",
                arguments: [original.id]), let kind = FundKind(rawValue: event["kind"])
        else { return }
        let itemID: String = event["item_id"]
        if kind.reservesFunds {
            try db.execute(
                sql: "UPDATE holds SET ended_at=NULL,settled_by=NULL WHERE id=? AND settled_by=?",
                arguments: [itemID, original.id])
            guard db.changesCount == 1 else { throw LedgerError.inconsistentData }
        } else if kind == .deposit {
            let releaseID: String = event["id"]
            let command = try LedgerCommand(UUID(), date: Date(timeIntervalSince1970: TimeInterval(undo.seconds)))
            try command.start(db, action: "undo", undoOf: releaseID)
            try command.reverseLines(db, transactionID: releaseID, businessDay: event["business_day"])
            try command.post(db)
        } else if kind == .refund, let expense = original.originalExpenseID,
            try Int.fetchOne(
                db, sql: "SELECT count(*) FROM v_fund_progress WHERE expense_id=? AND is_open=1",
                arguments: [expense]) ?? 0 > 1
        {
            throw FundError.pendingRefund
        }
    }
}
