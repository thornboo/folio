import GRDB

/// Load all cards in three reads, keeping account, schedule and statement totals in the same transaction.
enum CreditQueries {
    static func accounts(_ db: Database) throws -> [CreditAccount] {
        let profiles = try Row.fetchAll(
            db,
            sql: """
                SELECT a.id, a.kind, a.name, a.known_from, a.opening_through, p.credit_limit_minor, p.statement_day,
                       p.payment_day, p.pay_from_id, b.balance_minor, b.difference_minor
                FROM accounts a
                LEFT JOIN credit_profiles p ON p.account_id = a.id
                JOIN v_debt_coverage b ON b.account_id = a.id
                WHERE a.kind IN ('credit_card', 'pay_later') AND a.archived_at IS NULL
                ORDER BY a.rowid
                """)
        guard !profiles.isEmpty else { return [] }
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT i.id, i.statement_id, d.account_id, t.business_day, t.memo, t.kind,
                       i.principal_minor AS amount, b.principal_minor AS remaining,
                       b.interest_minor, b.fee_minor, t.id AS origin_id
                FROM installments i
                JOIN debt_plans d ON d.id = i.plan_id
                JOIN credit_profiles p ON p.account_id = d.account_id
                JOIN v_installment_balances b ON b.installment_id = i.id
                LEFT JOIN transactions t ON t.id = d.origin_id AND t.status = 'posted'
                ORDER BY t.business_day, t.occurred_at, t.rowid
                """)
        var pending: [String: [CreditItem]] = [:]
        var billed: [String: [CreditItem]] = [:]
        for row in rows {
            let id: String = row["id"]
            let kind: String? = row["kind"]
            let amount: Int64 = row["amount"]
            let remaining: Int64 = row["remaining"]
            // This workflow handles ordinary purchases and opening principal, not installment loans.
            guard let origin: String = row["origin_id"], origin == id, kind == "expense" || kind == "opening",
                amount > 0, (0...amount).contains(remaining),
                row["interest_minor"] as Int64 == 0, row["fee_minor"] as Int64 == 0
            else { throw LedgerError.inconsistentData }
            let item = CreditItem(
                id: id, businessDay: row["business_day"], memo: row["memo"],
                isOpening: kind == "opening", amountFen: amount, remainingFen: remaining)
            if let statementID: String = row["statement_id"] {
                billed[statementID, default: []].append(item)
            } else {
                guard amount == remaining else { throw LedgerError.inconsistentData }
                pending[row["account_id"], default: []].append(item)
            }
        }
        var statements: [String: [CreditStatement]] = [:]
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT s.*, EXISTS(
                    SELECT 1 FROM installments i JOIN v_posted_lines p ON p.installment_id=i.id
                    WHERE i.statement_id=s.id AND p.transaction_kind='repayment'
                ) AS has_payment FROM credit_statements s ORDER BY closes_on DESC
                """)
        {
            let id: String = row["id"]
            let items = billed[id] ?? []
            let amount: Int64 = row["reported_minor"]
            guard amount > 0, try items.total(\.amountFen) == amount else { throw LedgerError.inconsistentData }
            statements[row["account_id"], default: []].append(
                CreditStatement(
                    id: id, closesOn: row["closes_on"], dueOn: row["due_on"],
                    amountFen: amount, remainingFen: try items.total(\.remainingFen), items: items,
                    hasPaymentHistory: row["has_payment"]))
        }
        return try profiles.map { row in
            let id: String = row["id"]
            let items = pending[id] ?? []
            let unbilled = try items.total(\.amountFen)
            guard let kind = AccountKind(rawValue: row["kind"]), let openingDay: String = row["known_from"],
                let balance: Int64 = row["balance_minor"], balance >= unbilled,
                let difference: Int64 = row["difference_minor"], difference == 0,
                let close: Int = row["statement_day"], let pay: Int = row["payment_day"]
            else { throw LedgerError.inconsistentData }
            return CreditAccount(
                id: id, name: row["name"], kind: kind, openingDay: openingDay, limitFen: row["credit_limit_minor"],
                statementDay: close, paymentDay: pay, payFromID: row["pay_from_id"],
                outstandingFen: balance, unbilledFen: unbilled, unbilled: items, statements: statements[id] ?? [],
                openingThrough: row["opening_through"])
        }
    }

    static func account(_ id: String, in db: Database) throws -> CreditAccount {
        guard let account = try accounts(db).first(where: { $0.id == id }) else { throw LedgerError.invalidAccount }
        return account
    }

    static func statement(_ id: String, in db: Database) throws -> (CreditAccount, CreditStatement) {
        for account in try accounts(db) {
            if let statement = account.statements.first(where: { $0.id == id }) { return (account, statement) }
        }
        throw CreditError.statementUnavailable
    }
}
