import Foundation
import GRDB

enum BalanceQueries {
    static func account(_ db: Database, id: String) throws -> BalanceAccount {
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT a.id,a.name,a.kind,a.known_from,a.opening_through,b.balance_minor,
                           (SELECT coalesce(sum(amount_minor),0) FROM holds WHERE account_id=a.id AND ended_at IS NULL) held
                    FROM accounts a JOIN v_account_balances b ON b.account_id=a.id
                    WHERE a.id=? AND a.archived_at IS NULL AND (a.is_spendable=1 OR a.kind IN ('credit_card','pay_later'))
                    """, arguments: [id]),
            let kind = AccountKind(rawValue: row["kind"]), let value: Int64 = row["balance_minor"],
            let day: String = row["known_from"]
        else { throw LedgerError.invalidAccount }
        return BalanceAccount(
            id: id, name: row["name"], kind: kind, ledgerFen: value, heldFen: row["held"],
            openingDay: day, openingThrough: row["opening_through"])
    }

    /// Keep the recorded difference immutable. For the latest check on each
    /// account, replay movements through the observed second, including any
    /// adjustment for that check even if it was confirmed later. An undo
    /// cancels its original posting regardless of the time of the undo.
    static func checks(_ db: Database, accountID: String? = nil) throws -> [BalanceCheck] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT c.*, m.id AS adjustment_id,t.occurred_at AS adjusted_at,u.occurred_at AS reversed_at
                FROM balance_checks c
                LEFT JOIN balance_adjustments m ON m.check_id=c.id
                LEFT JOIN transactions t ON t.id=m.id AND t.status='posted'
                LEFT JOIN transactions u ON u.related_id=m.id AND u.kind='reversal' AND u.status='posted'
                WHERE c.source_scope='manual:' || c.id AND (? IS NULL OR c.account_id=?)
                ORDER BY c.as_of DESC,c.rowid DESC
                """, arguments: [accountID, accountID])
        var seen = Set<String>()
        return try rows.map { row in
            let account: String = row["account_id"]
            let adjustment: String? = row["adjustment_id"]
            let observed: Int64 = row["observed_minor"]
            let ledger: Int64 = row["ledger_minor"]
            let seconds: Int64 = row["as_of"]
            let (difference, overflow) = observed.subtractingReportingOverflow(ledger)
            guard !overflow, difference != .min else { throw LedgerError.inconsistentData }
            let reviewed: Int64? =
                seen.insert(account).inserted
                ? try balance(db, accountID: account, through: seconds, including: adjustment) : nil
            return BalanceCheck(
                id: row["id"], accountID: account, checkedAt: Date(timeIntervalSince1970: Double(seconds)),
                observedFen: observed, ledgerFen: ledger, differenceFen: difference, note: row["note"],
                adjustmentID: adjustment,
                adjustedAt: (row["adjusted_at"] as Int64?).map { Date(timeIntervalSince1970: Double($0)) },
                reversedAt: (row["reversed_at"] as Int64?).map { Date(timeIntervalSince1970: Double($0)) },
                reviewedFen: reviewed)
        }
    }

    private static func balance(_ db: Database, accountID: String, through seconds: Int64, including id: String?)
        throws -> Int64
    {
        let result = try Int64.fetchOne(
            db,
            sql: """
                SELECT CASE WHEN a.is_spendable=1 THEN coalesce(sum(p.amount_minor),0)
                            ELSE -coalesce(sum(p.amount_minor),0) END
                FROM accounts a LEFT JOIN v_posted_lines p ON a.id=p.account_id
                 AND p.transaction_kind<>'reversal'
                 AND (p.occurred_at<=? OR p.transaction_id=?)
                 AND (p.business_day>a.known_from OR (p.business_day=a.known_from AND
                      (a.opening_through IS NULL OR p.transaction_kind='opening' OR p.occurred_at>a.opening_through)))
                 AND NOT EXISTS (SELECT 1 FROM transactions r
                      WHERE r.related_id=p.transaction_id AND r.status='posted' AND r.kind='reversal')
                WHERE a.id=? GROUP BY a.id
                """, arguments: [seconds, id, accountID])
        guard let result else { throw LedgerError.inconsistentData }
        return result
    }
}
