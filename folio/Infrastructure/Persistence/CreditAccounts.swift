import Foundation
import GRDB

extension LedgerStore {
    @discardableResult
    func addCreditAccount(
        name: String, kind: AccountKind, limitFen: Int64? = nil,
        statementDay: Int, paymentDay: Int, payFromID: String? = nil,
        openingDebtFen: Int64 = 0, requestID: UUID = UUID(), date: Date? = nil,
        basis: OpeningBasis = .startOfDay
    ) async throws -> String {
        guard let name = cleaned(name) else { throw LedgerError.invalidName }
        guard kind.isCredit else { throw LedgerError.invalidAccount }
        guard openingDebtFen >= 0 else { throw LedgerError.invalidAmount }
        let command = try LedgerCommand(requestID, date: date ?? Date())
        return try await queue.write { db in
            if try command.alreadyApplied(db) {
                let matches = try Bool.fetchOne(
                    db,
                    sql: """
                        SELECT EXISTS(
                          SELECT 1 FROM accounts a JOIN credit_profiles c ON c.account_id = a.id
                          LEFT JOIN postings p ON p.transaction_id = a.id AND p.account_id = a.id
                          WHERE a.id = ? AND a.name = ? AND a.kind = ? AND COALESCE(p.amount_minor,0) = ?
                            AND c.credit_limit_minor IS ? AND c.statement_day = ? AND c.payment_day = ?
                            AND c.pay_from_id IS ? AND (? OR a.known_from = ?)
                            AND (a.opening_through IS NOT NULL) = ?
                            AND (? OR a.opening_through IS NULL OR a.opening_through = ?))
                        """,
                    arguments: [
                        command.id, name, kind.rawValue, -openingDebtFen, limitFen, statementDay, paymentDay,
                        payFromID, date == nil, command.day,
                        basis == .current, date == nil, command.seconds,
                    ])
                guard matches == true else { throw LedgerError.mismatchedRetry }
                return command.id
            }
            try LedgerCommand.checkCreditTerms(
                db, limitFen: limitFen, outstanding: openingDebtFen,
                statementDay: statementDay, paymentDay: paymentDay, payFromID: payFromID)
            try command.createAccount(db, name: name, kind: kind, basis: basis)
            try db.execute(
                sql: """
                    INSERT INTO credit_profiles(account_id,credit_limit_minor,statement_day,payment_day,pay_from_id)
                    VALUES (?,?,?,?,?)
                    """, arguments: [command.id, limitFen, statementDay, paymentDay, payFromID])
            if openingDebtFen > 0 {
                let equity = try counterpart(db, kind: .equity)
                try command.beginJournal(db, kind: "opening")
                try command.insertLine(db, account: command.id, amount: -openingDebtFen)
                try command.insertLine(db, account: equity, amount: openingDebtFen)
                try command.scheduleCredit(db, accountID: command.id, amount: openingDebtFen)
                try command.post(db)
            }
            _ = try CreditQueries.account(command.id, in: db)
            return command.id
        }
    }
}

extension LedgerCommand {
    static func checkCreditTerms(
        _ db: Database, limitFen: Int64?, outstanding: Int64, statementDay: Int,
        paymentDay: Int, payFromID: String?
    ) throws {
        guard (1...31).contains(statementDay), (1...31).contains(paymentDay) else {
            throw CreditError.invalidSchedule
        }
        if let limitFen, limitFen < outstanding || limitFen <= 0 { throw CreditError.invalidLimit }
        if let payFromID {
            let valid = try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS(SELECT 1 FROM accounts WHERE id=? AND is_spendable=1 AND archived_at IS NULL)
                    """, arguments: [payFromID])
            guard valid == true else { throw CreditError.invalidPayer }
        }
    }

    /// One ordinary purchase creates one principal item. Issuing a statement only groups those items.
    func scheduleCredit(_ db: Database, accountID: String, amount: Int64, batch: ImportPostings? = nil) throws {
        let card =
            try batch?.charge(db, accountID: accountID, amount: amount) ?? CreditQueries.account(accountID, in: db)
        if let available = card.purchaseCapacityFen, amount > available { throw CreditError.overLimit }
        guard !card.outstandingFen.addingReportingOverflow(amount).overflow else { throw LedgerError.invalidAmount }
        try schedulePrincipal(db, card: card, amount: amount)
    }

    /// Actual debt may already exceed the configured limit. A calibration uses
    /// the ordinary due dates but is not a request to authorize new spending.
    func schedulePrincipal(_ db: Database, card: CreditAccount, amount: Int64) throws {
        guard
            let close = CreditCycle.closingDay(
                for: day, statementDay: card.statementDay, after: card.statements.first?.closesOn),
            let due = CreditCycle.dueDay(for: close, paymentDay: card.paymentDay)
        else { throw CreditError.invalidSchedule }
        try db.execute(
            sql: """
                INSERT INTO debt_plans(id,account_id,name,origin_id,pay_from_id,reserve_mode)
                VALUES (?,?,?,?,?,'current_period')
                """, arguments: [id, card.id, card.name, id, card.payFromID])
        try db.execute(
            sql: """
                INSERT INTO installments(id,plan_id,sequence,due_on,principal_minor) VALUES (?,?,1,?,?)
                """, arguments: [id, id, due, amount])
    }

    /// The posted purchase remains immutable. Drop only its unconfirmed, unallocated schedule.
    func cancelUnbilledIfNeeded(_ db: Database, original: LedgerEntry) throws {
        guard
            let kind: String = try String.fetchOne(
                db, sql: "SELECT kind FROM accounts WHERE id=?",
                arguments: [original.draft.accountID]),
            AccountKind(rawValue: kind)?.isCredit == true
        else { return }
        try db.execute(
            sql: """
                DELETE FROM installments WHERE id=? AND plan_id=? AND statement_id IS NULL
                """, arguments: [original.id, original.id])
        guard db.changesCount == 1 else { throw CreditError.billedPurchase }
        // An empty plan with a settled reserve still owns immutable movement history.
        if let held = try Int64.fetchOne(
            db, sql: "SELECT reserved_minor FROM v_reserves WHERE plan_id=?", arguments: [original.id])
        {
            guard held == 0 else { throw LedgerError.inconsistentData }
            return
        }
        try db.execute(sql: "DELETE FROM debt_plans WHERE id=? AND origin_id=?", arguments: [original.id, original.id])
        guard db.changesCount == 1 else { throw LedgerError.inconsistentData }
    }
}
