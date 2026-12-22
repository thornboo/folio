import Foundation
import GRDB

extension LedgerStore {
    /// This is a real deposit. Post it once and mark the whole deposit as a
    /// return of an advance in the same transaction, before any new snapshot.
    @discardableResult
    func receiveExpense(
        _ expense: LedgerEntry, claim: ExpenseClaim, amountFen: Int64, accountID: String,
        date: Date, reviewedDepositIDs: Set<String> = [], requestID: UUID = UUID()
    ) async throws -> String {
        let command = try LedgerCommand(requestID, date: Date())
        let deposit = try LedgerCommand(UUID(), date: date)
        return try await queue.write { db in
            let input: [String?] = [expense.id, claim.id, String(amountFen), accountID, String(deposit.seconds)]
            guard try command.beginPlanChange(db, field: "receiveExpense", values: input, action: "edit") else {
                guard
                    let id = try String.fetchOne(
                        db, sql: "SELECT transaction_id FROM expense_recoveries WHERE id=?",
                        arguments: [command.id])
                else { throw LedgerError.inconsistentData }
                return id
            }
            try Self.checkClaim(db, expense: expense, claim: claim, amountFen: amountFen, day: deposit.day)
            // An import may have completed while the confirmation sheet was open.
            // A previously saved request has already returned above.
            let existing = try String.fetchAll(
                db,
                sql: """
                    SELECT id FROM v_expense_recovery_candidates
                    WHERE account_id=? AND amount_minor=? AND business_day>=?
                    """, arguments: [accountID, amountFen, expense.businessDay])
            guard Set(existing) == reviewedDepositIDs else { throw ExpenseError.recheckDeposits }
            let draft = EntryDraft(
                kind: .income, amountFen: amountFen, accountID: accountID, memo: "\(claim.kind.title)收回 · \(claim.name)"
            )
            try Self.postEntry(db, command: deposit, input: draft)
            try command.attachRecovery(db, claim: claim, entryID: deposit.id, amountFen: amountFen, created: true)
            return deposit.id
        }
    }

    /// An imported or manual deposit is already in cash. Attaching it only
    /// reclassifies the receipt and closes that portion of the receivable.
    func linkExpenseRecovery(
        _ expense: LedgerEntry, claim: ExpenseClaim, receipt: LedgerEntry, requestID: UUID = UUID()
    ) async throws {
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            guard
                try command.beginPlanChange(
                    db, field: "linkRecovery", values: [expense.id, claim.id, receipt.id], action: "edit")
            else { return }
            guard let current = try ManualJournal.entries(db, id: receipt.id).first,
                receipt.canReceiveShare, current.canReceiveShare, current.draft == receipt.draft
            else { throw ExpenseError.invalidReceipt }
            try Self.checkClaim(
                db, expense: expense, claim: claim, amountFen: current.amountFen, day: current.businessDay)
            try command.attachRecovery(
                db, claim: claim, entryID: current.id, amountFen: current.amountFen, created: false)
        }
    }

    func undoExpenseRecovery(_ recovery: ExpenseRecovery, requestID: UUID = UUID()) async throws {
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            if try command.alreadyApplied(db) {
                guard
                    try String.fetchOne(
                        db, sql: "SELECT released_by FROM expense_recoveries WHERE id=? AND transaction_id=?",
                        arguments: [recovery.id, recovery.entryID]) == command.id
                else { throw LedgerError.mismatchedRetry }
                return
            }
            guard
                let row = try Row.fetchOne(
                    db, sql: "SELECT * FROM v_expense_recoveries WHERE id=?", arguments: [recovery.id]),
                (row["transaction_id"] as String) == recovery.entryID,
                (row["amount_minor"] as Int64) == recovery.amountFen,
                (row["created_entry"] as Bool) == recovery.created
            else { throw ExpenseError.stale }
            if recovery.created {
                try Self.reverseEntry(db, command: command, transactionID: recovery.entryID)
            } else {
                try command.start(db, action: "undo", undoOf: recovery.id)
                try command.releaseRecovery(db, id: recovery.id)
            }
        }
    }

    /// An unpaid balance the user agrees to bear belongs to the purchase
    /// date. Neither accepting nor reopening it moves money.
    func setClaimAbsorbed(
        _ expense: LedgerEntry, claim: ExpenseClaim, absorbed: Bool, requestID: UUID = UUID()
    ) async throws {
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            let values: [String?] = [
                expense.id, claim.id, claim.closedBy, String(claim.remainingFen), String(absorbed),
            ]
            guard try command.beginPlanChange(db, field: "absorbExpense", values: values, action: "edit") else {
                return
            }
            let current = try ExpenseQueries.current(db, expense)
            guard current.claims.contains(claim), absorbed ? claim.remainingFen > 0 : claim.closedBy != nil
            else { throw ExpenseError.stale }
            let changed = absorbed ? command.id : nil
            try db.execute(
                sql: "UPDATE expense_parts SET closed_by=? WHERE id=? AND closed_by IS ?",
                arguments: [changed, claim.id, claim.closedBy])
            guard db.changesCount == 1 else { throw ExpenseError.stale }
            try command.log(
                db, entity: "expense_parts", key: claim.id, field: "closed_by", old: claim.closedBy, new: changed)
            _ = try ManualJournal.spending(db, on: current.businessDay)
        }
    }

    private static func checkClaim(
        _ db: Database, expense: LedgerEntry, claim: ExpenseClaim, amountFen: Int64, day: String
    ) throws {
        let current = try ExpenseQueries.current(db, expense)
        guard current.claims.contains(claim), claim.closedBy == nil else { throw ExpenseError.stale }
        guard amountFen > 0, amountFen <= claim.remainingFen else { throw ExpenseError.excess }
        guard day >= current.businessDay else { throw ExpenseError.invalidReceipt }
        // An unsettled merchant refund may still reduce a share. Leave it
        // enough room so the two sources cannot recover the same principal.
        if let id = try FundQueries.refundID(db, expense: expense.id) {
            let pending = try FundQueries.open(db, id: id, on: BusinessDay.local(Date()))
            guard current.recoverableRefundFen - amountFen >= pending.remainingFen else { throw ExpenseError.excess }
        }
    }
}

extension LedgerCommand {
    fileprivate func attachRecovery(
        _ db: Database, claim: ExpenseClaim, entryID: String, amountFen: Int64, created: Bool
    ) throws {
        try db.execute(
            sql: """
                INSERT INTO expense_recoveries(id,part_id,transaction_id,amount_minor,created_entry)
                VALUES (?,?,?,?,?)
                """, arguments: [id, claim.id, entryID, amountFen, created])
        try log(db, entity: "expense_recoveries", key: claim.id, field: "transaction_id", new: entryID)
    }

    func releaseRecovery(_ db: Database, id recovery: String) throws {
        try db.execute(
            sql: """
                UPDATE expense_recoveries SET released_by=? WHERE id=? AND released_by IS NULL
                    AND part_id IN (SELECT id FROM expense_parts WHERE closed_by IS NULL)
                """, arguments: [id, recovery])
        guard db.changesCount == 1 else { throw ExpenseError.hasReceipts }
        try log(db, entity: "expense_recoveries", key: recovery, field: "released_by", new: id)
    }
}
