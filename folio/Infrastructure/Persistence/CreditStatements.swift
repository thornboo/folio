import Foundation
import GRDB

extension LedgerStore {
    /// Reconciliation does not create a second expense or move any cash.
    @discardableResult
    func closeStatement(
        accountID: String, closesOn: Date, dueOn: Date, reportedFen: Int64? = nil,
        includedIDs: Set<String>? = nil, requestID: UUID = UUID()
    ) async throws -> String {
        let close = BusinessDay.local(closesOn)
        let due = BusinessDay.local(dueOn)
        let command = try LedgerCommand(requestID, date: Date())
        return try await queue.write { db in
            let card = try CreditQueries.account(accountID, in: db)
            if try command.alreadyApplied(db) {
                guard let bill = card.statements.first(where: { $0.id == command.id }),
                    bill.closesOn == close, bill.dueOn == due,
                    reportedFen == nil || reportedFen == bill.amountFen,
                    includedIDs == nil || includedIDs == Set(bill.items.map(\.id))
                else { throw LedgerError.mismatchedRetry }
                return command.id
            }
            guard close >= card.openingDay, close <= command.day, due >= close else {
                throw CreditError.invalidStatementDates
            }
            if let last = card.statements.first, last.closesOn >= close { throw CreditError.alreadyClosed }
            let items = try card.billable(on: close).filter { includedIDs?.contains($0.id) ?? true }
            if let includedIDs, items.count != includedIDs.count { throw CreditError.staleSelection }
            guard !items.isEmpty else { throw CreditError.noPurchases }
            let amount = try items.total(\.amountFen)
            if let reportedFen, amount != reportedFen { throw CreditError.statementMismatch }

            try command.start(db, action: "reconcile")
            try db.execute(
                sql: """
                    INSERT INTO credit_statements(id,account_id,closes_on,due_on,reported_minor)
                    VALUES (?,?,?,?,?)
                    """, arguments: [command.id, accountID, close, due, amount])
            // Keep the confirmed terms even if this never-paid statement is later withdrawn.
            try command.log(db, entity: "credit_statements", key: command.id, field: "account_id", new: accountID)
            try command.log(db, entity: "credit_statements", key: command.id, field: "closes_on", new: close)
            try command.log(db, entity: "credit_statements", key: command.id, field: "due_on", new: due)
            try command.log(
                db, entity: "credit_statements", key: command.id, field: "reported_minor", new: String(amount))
            for item in items {
                try command.assign(db, itemID: item.id, statementID: command.id, issuedFen: item.amountFen, due: due)
            }
            try command.refreshPending(db, accountID: accountID)
            return command.id
        }
    }

    /// Only a never-paid latest statement can be withdrawn. Issued terms and membership stay in the audit log.
    @discardableResult
    func withdrawStatement(statementID: String, requestID: UUID = UUID()) async throws -> String {
        let command = try LedgerCommand(requestID, date: Date())
        return try await queue.write { db in
            if try command.alreadyApplied(db) {
                let withdrawn = try String.fetchOne(
                    db,
                    sql: """
                        SELECT u.undo_of FROM operations u JOIN operations original ON original.id = u.undo_of
                        WHERE u.id=? AND original.action='reconcile'
                        """, arguments: [command.id])
                guard withdrawn == statementID else { throw LedgerError.mismatchedRetry }
                return command.id
            }
            let (card, bill) = try CreditQueries.statement(statementID, in: db)
            guard bill.financedFen == 0 else { throw FinancingError.financed }
            guard card.statements.first?.id == statementID, !bill.hasPaymentHistory else {
                throw CreditError.statementInUse
            }
            try command.start(db, action: "undo", undoOf: statementID)
            for item in bill.items {
                try command.assign(db, itemID: item.id, statementID: nil, due: nil)
            }
            try db.execute(sql: "DELETE FROM credit_statements WHERE id=?", arguments: [statementID])
            guard db.changesCount == 1 else { throw CreditError.statementUnavailable }
            try command.refreshPending(db, accountID: card.id)
            return command.id
        }
    }
}

extension LedgerCommand {
    func log(_ db: Database, entity: String, key: String, field: String, old: String? = nil, new: String?) throws {
        try db.execute(
            sql: """
                INSERT INTO change_log(operation_id,entity,entity_id,field,old_value,new_value)
                VALUES (?,?,?,?,?,?)
                """, arguments: [id, entity, key, field, old, new])
    }

    fileprivate func assign(_ db: Database, itemID: String, statementID: String?, issuedFen: Int64? = nil, due: String?)
        throws
    {
        let previous: String? = try String.fetchOne(
            db, sql: "SELECT statement_id FROM installments WHERE id=?", arguments: [itemID])
        try log(db, entity: "installments", key: itemID, field: "statement_id", old: previous, new: statementID)
        try db.execute(
            sql: "UPDATE installments SET statement_id=?,issued_minor=? WHERE id=?",
            arguments: [statementID, issuedFen, itemID])
        guard db.changesCount == 1 else { throw CreditError.staleSelection }
        if let due { try updateDue(db, itemID: itemID, due: due) }
    }

    private func updateDue(_ db: Database, itemID: String, due: String) throws {
        guard
            let previous = try String.fetchOne(
                db, sql: "SELECT due_on FROM installments WHERE id=?", arguments: [itemID])
        else {
            throw LedgerError.inconsistentData
        }
        if previous == due { return }
        try log(db, entity: "installments", key: itemID, field: "due_on", old: previous, new: due)
        try db.execute(sql: "UPDATE installments SET due_on=? WHERE id=?", arguments: [due, itemID])
    }

    /// Items returning from a withdrawn bill use the latest account settings, just like new purchases.
    func refreshPending(_ db: Database, accountID: String) throws {
        let card = try CreditQueries.account(accountID, in: db)
        // A fully offset purchase can become payable again if a return is
        // reversed. Keep its due date current while it is hidden from billing.
        let pending = try Row.fetchAll(
            db,
            sql: """
                SELECT i.id,t.business_day FROM installments i JOIN debt_plans d ON d.id=i.plan_id
                JOIN transactions t ON t.id=d.origin_id
                WHERE d.account_id=? AND i.statement_id IS NULL AND i.id=d.origin_id
                """, arguments: [accountID])
        guard !pending.isEmpty else { return }
        try db.execute(
            sql: """
                UPDATE debt_plans SET name=?,pay_from_id=? WHERE account_id=? AND id=origin_id
                  AND (name<>? OR pay_from_id IS NOT ?)
                  AND id IN (SELECT plan_id FROM installments WHERE statement_id IS NULL)
                """, arguments: [card.name, card.payFromID, accountID, card.name, card.payFromID])
        for item in pending {
            guard
                let close = CreditCycle.closingDay(
                    for: item["business_day"], statementDay: card.statementDay,
                    after: card.statements.first?.closesOn),
                let due = CreditCycle.dueDay(for: close, paymentDay: card.paymentDay)
            else { throw CreditError.invalidSchedule }
            try updateDue(db, itemID: item["id"], due: due)
        }
    }
}
