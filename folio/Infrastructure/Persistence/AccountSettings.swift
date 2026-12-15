import Foundation
import GRDB

extension LedgerStore {
    /// Edit metadata, never balances or the account's ledger class. An issued statement retains its actual dates.
    func updateAccount(
        accountID: String, name: String, credit: CreditTerms? = nil, requestID: UUID = UUID()
    ) async throws {
        guard let name = cleaned(name) else { throw LedgerError.invalidName }
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            let fields = accountFields(name: name, credit: credit)
            if try command.alreadyApplied(db) {
                let saved = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT field, new_value FROM change_log c JOIN operations o ON c.operation_id=o.id
                        WHERE c.operation_id=? AND o.action='edit' AND c.entity_id=?
                            AND c.entity IN ('accounts','credit_profiles')
                        """, arguments: [command.id, accountID])
                guard saved.count == fields.count,
                    fields.allSatisfy({ field in
                        saved.contains {
                            ($0["field"] as String) == field.name && ($0["new_value"] as String?) == field.value
                        }
                    })
                else { throw LedgerError.mismatchedRetry }
                return
            }
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT name,kind FROM accounts WHERE id=? AND archived_at IS NULL
                            AND (is_spendable=1 OR kind IN ('credit_card','pay_later'))
                        """, arguments: [accountID]), let kind = AccountKind(rawValue: row["kind"]),
                kind.isCredit == (credit != nil)
            else { throw LedgerError.invalidAccount }
            try LedgerCommand.checkName(db, name: name, excluding: accountID)
            let current = try kind.isCredit ? CreditQueries.account(accountID, in: db) : nil
            let previous = accountFields(name: row["name"], credit: current?.terms)
            try command.start(db, action: "edit")
            for (before, after) in zip(previous, fields) {
                try command.log(
                    db, entity: after.name == "name" ? "accounts" : "credit_profiles",
                    key: accountID, field: after.name, old: before.value, new: after.value)
            }
            try db.execute(sql: "UPDATE accounts SET name=? WHERE id=?", arguments: [name, accountID])
            if let current, let credit {
                try LedgerCommand.checkCreditTerms(
                    db, limitFen: credit.limitFen,
                    outstanding: credit.limitFen == current.limitFen ? 0 : current.outstandingFen,
                    statementDay: credit.statementDay, paymentDay: credit.paymentDay, payFromID: credit.payFromID)
                try db.execute(
                    sql: """
                        UPDATE credit_profiles SET credit_limit_minor=?,statement_day=?,payment_day=?,pay_from_id=?
                        WHERE account_id=?
                        """,
                    arguments: [credit.limitFen, credit.statementDay, credit.paymentDay, credit.payFromID, accountID])
                try db.execute(
                    sql: """
                        UPDATE debt_plans SET name=?,pay_from_id=? WHERE account_id=?
                            AND id IN (SELECT plan_id FROM installments WHERE statement_id IS NULL)
                        """, arguments: [name, credit.payFromID, accountID])
                try command.refreshPending(db, accountID: accountID)
            }
        }
    }
}

private func accountFields(name: String, credit: CreditTerms?) -> [(name: String, value: String?)] {
    var fields: [(String, String?)] = [("name", name)]
    if let credit {
        fields += [
            ("credit_limit_minor", credit.limitFen.map(String.init)),
            ("statement_day", String(credit.statementDay)), ("payment_day", String(credit.paymentDay)),
            ("pay_from_id", credit.payFromID),
        ]
    }
    return fields
}
