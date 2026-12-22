import Foundation
import GRDB

extension LedgerStore {
    /// Recording an observation alone never posts money.
    @discardableResult
    func recordBalanceCheck(
        accountID: String, observedFen: Int64, expectedLedgerFen: Int64, note: String? = nil,
        requestID: UUID = UUID(), date: Date? = nil
    ) async throws -> String {
        let command = try LedgerCommand(requestID, date: date ?? Date())
        let note = cleaned(note)
        guard (note?.unicodeScalars.count ?? 0) <= 160, note?.contains("\0") != true else {
            throw BalanceCheckError.invalidNote
        }
        return try await queue.write { db in
            if try command.alreadyApplied(db) {
                let prior = try BalanceQueries.checks(db, accountID: accountID).first { $0.id == command.id }
                guard let prior, prior.observedFen == observedFen, prior.ledgerFen == expectedLedgerFen,
                    prior.note == note, date == nil || Int64(prior.checkedAt.timeIntervalSince1970) == command.seconds
                else { throw LedgerError.mismatchedRetry }
                return command.id
            }
            let account = try BalanceQueries.account(db, id: accountID)
            guard account.ledgerFen == expectedLedgerFen else { throw BalanceCheckError.stale }
            _ = try account.difference(observedFen: observedFen)
            guard command.day >= account.openingDay, command.seconds >= (account.openingThrough ?? .min) else {
                throw LedgerError.beforeOpening
            }
            try command.start(db, action: "reconcile")
            try db.execute(
                sql: """
                    INSERT INTO balance_checks(id,account_id,as_of,observed_minor,ledger_minor,source_scope,confirmed_at,note)
                    VALUES (?,?,?,?,?,'manual:' || ?,?,?)
                    """,
                arguments: [
                    command.id, accountID, command.seconds, observedFen, expectedLedgerFen, command.id, command.seconds,
                    note,
                ])
            guard let saved = try BalanceQueries.checks(db, accountID: accountID).first,
                saved.id == command.id, saved.reviewedFen == expectedLedgerFen
            else { throw BalanceCheckError.stale }
            return command.id
        }
    }

    /// The original check fixes the account and amount. A new observation or a
    /// corrected statement invalidates the preview before any journal is written.
    @discardableResult
    func adjustBalance(checkID: String, requestID: UUID = UUID(), date: Date? = nil) async throws -> String {
        let command = try LedgerCommand(requestID, date: date ?? Date())
        return try await queue.write { db in
            if try command.alreadyApplied(db) {
                let saved = try String.fetchOne(
                    db, sql: "SELECT check_id FROM balance_adjustments WHERE id=?", arguments: [command.id])
                guard saved == checkID else { throw LedgerError.mismatchedRetry }
                return command.id
            }
            guard
                let accountID = try String.fetchOne(
                    db, sql: "SELECT account_id FROM balance_checks WHERE id=?", arguments: [checkID]),
                let check = try BalanceQueries.checks(db, accountID: accountID).first, check.id == checkID
            else { throw BalanceCheckError.stale }
            guard check.differenceFen != 0 else { throw BalanceCheckError.alreadyMatched }
            let account = try BalanceQueries.account(db, id: accountID)
            guard check.canAdjust, account.ledgerFen == check.ledgerFen,
                command.seconds >= Int64(check.checkedAt.timeIntervalSince1970)
            else { throw BalanceCheckError.stale }
            let kind = try command.checkAccount(accountID, in: db, allowCredit: true)
            let posted = kind.isCredit ? -check.differenceFen : check.differenceFen
            try command.start(db, action: "reconcile")
            try command.beginJournal(db, kind: "adjustment")
            try command.insertLine(db, account: accountID, amount: posted)
            try command.insertLine(db, account: counterpart(db, kind: .equity), amount: -posted)
            try db.execute(
                sql: "INSERT INTO balance_adjustments(id,check_id) VALUES (?,?)", arguments: [command.id, checkID])
            if kind.isCredit && check.differenceFen > 0 {
                let card = try CreditQueries.account(accountID, in: db)
                try command.schedulePrincipal(db, card: card, amount: check.differenceFen)
            }
            try command.post(db)
            try Self.verifyBalance(db, account: account, expected: check.observedFen)
            return command.id
        }
    }

    /// Reverse the exact original delta, never replace today's balance with an old snapshot.
    @discardableResult
    func undoBalanceAdjustment(
        id: String, expectedLedgerFen: Int64, requestID: UUID = UUID(), date: Date? = nil
    ) async throws -> String {
        let command = try LedgerCommand(requestID, date: date ?? Date())
        return try await queue.write { db in
            if try command.alreadyApplied(db) {
                guard
                    try String.fetchOne(
                        db, sql: "SELECT undo_of FROM operations WHERE id=? AND action='undo'", arguments: [command.id])
                        == id
                else { throw LedgerError.mismatchedRetry }
                return command.id
            }
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT c.account_id,c.observed_minor-c.ledger_minor AS delta,t.business_day,t.occurred_at,
                               EXISTS (SELECT 1 FROM transactions r WHERE r.related_id=t.id
                                       AND r.kind='reversal' AND r.status='posted') AS reversed
                        FROM balance_adjustments m JOIN transactions t ON t.id=m.id AND t.status='posted'
                        JOIN balance_checks c ON c.id=m.check_id WHERE m.id=?
                        """, arguments: [id])
            else { throw BalanceCheckError.adjustmentUnavailable }
            guard !(row["reversed"] as Bool) else { throw LedgerError.alreadyReversed }
            guard command.seconds >= (row["occurred_at"] as Int64) else { throw LedgerError.invalidDate }
            let account = try BalanceQueries.account(db, id: row["account_id"])
            guard account.ledgerFen == expectedLedgerFen else { throw BalanceCheckError.stale }
            let (expected, overflow) = expectedLedgerFen.subtractingReportingOverflow(row["delta"] as Int64)
            guard !overflow, expected != .min else { throw LedgerError.invalidAmount }
            try command.start(db, action: "undo", undoOf: id)
            try command.reverseLines(db, transactionID: id, businessDay: row["business_day"])
            try command.post(db, on: row["business_day"])
            try Self.verifyBalance(db, account: account, expected: expected)
            return command.id
        }
    }

    private static func verifyBalance(_ db: Database, account: BalanceAccount, expected: Int64) throws {
        guard try BalanceQueries.account(db, id: account.id).ledgerFen == expected else {
            throw LedgerError.inconsistentData
        }
        if account.kind.isCredit { _ = try CreditQueries.account(account.id, in: db) }
    }
}
