import GRDB

/// Keep account, schedule, return history and statement totals in the same transaction.
enum CreditQueries {
    /// One row per active hold, including older holds without a fund item.
    /// A preauthorization starts its repayment cycle only when the issuer confirms the charge.
    static let activeHoldsSQL = """
        SELECT h.id, h.account_id, h.amount_minor, h.started_at,
               coalesce((SELECT max(e.business_day) FROM fund_events e
                         WHERE e.item_id=h.id AND e.action='processing'),
                        CASE WHEN f.kind='expense' THEN f.business_day END) AS charge_day
        FROM holds h JOIN credit_profiles p ON p.account_id=h.account_id
        LEFT JOIN fund_items f ON f.id=h.id
        WHERE h.ended_at IS NULL
        """

    static func accounts(_ db: Database) throws -> [CreditAccount] {
        let profiles = try Row.fetchAll(
            db,
            sql: """
                WITH active AS (\(activeHoldsSQL)), held AS (
                    SELECT account_id, sum(amount_minor) AS total,
                           sum(amount_minor) FILTER (WHERE charge_day IS NOT NULL) AS pending
                    FROM active GROUP BY account_id
                )
                SELECT a.id, a.kind, a.name, a.known_from, a.opening_through, p.credit_limit_minor, p.statement_day,
                       p.payment_day, p.pay_from_id, b.balance_minor, b.difference_minor,
                       coalesce(h.total,0) AS held, coalesce(h.pending,0) AS pending_expense,
                       coalesce(f.outstanding,0) AS installment_principal
                FROM accounts a
                LEFT JOIN credit_profiles p ON p.account_id = a.id
                JOIN v_debt_coverage b ON b.account_id = a.id
                LEFT JOIN held h ON h.account_id=a.id
                LEFT JOIN (
                    SELECT i.account_id, sum(i.principal_minor) AS outstanding
                    FROM v_payable_installments i JOIN financing_contracts f ON f.id=i.plan_id
                    WHERE f.kind IN ('purchase','statement') GROUP BY i.account_id
                ) f ON f.account_id=a.id
                WHERE a.kind IN ('credit_card', 'pay_later') AND a.archived_at IS NULL
                ORDER BY a.rowid
                """)
        guard !profiles.isEmpty else { return [] }
        var histories = [String: CreditHistory]()
        for event in try Row.fetchAll(
            db,
            sql: """
                SELECT purchase_id,account_id,sum(amount_minor) AS amount_minor,business_day,occurred_at,0 AS is_payment
                FROM (
                    SELECT * FROM v_credit_returns
                    UNION ALL
                    SELECT purchase_id,account_id,-amount_minor,business_day,occurred_at FROM v_financing_returns
                )
                GROUP BY purchase_id,account_id,business_day,occurred_at HAVING sum(amount_minor)>0
                UNION ALL
                SELECT NULL,account_id,amount_minor,business_day,occurred_at,0 FROM v_credit_offsets
                UNION ALL
                SELECT p.installment_id,p.account_id,p.amount_minor,p.business_day,p.occurred_at,1
                FROM v_posted_lines p
                WHERE p.transaction_kind='repayment' AND p.component='principal'
                  AND NOT EXISTS (SELECT 1 FROM financing_payments m WHERE m.id=p.transaction_id)
                  AND p.account_id IN (SELECT account_id FROM v_credit_returns UNION SELECT account_id FROM v_credit_offsets)
                  AND NOT EXISTS (SELECT 1 FROM transactions r
                      WHERE r.related_id=p.transaction_id AND r.kind='reversal' AND r.status='posted')
                """)
        {
            histories[event["account_id"], default: CreditHistory()].movements.append(
                .init(
                    purchase: event["purchase_id"], day: event["business_day"], seconds: event["occurred_at"],
                    amount: event["amount_minor"], isPayment: event["is_payment"]))
        }
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT i.id, i.statement_id, d.account_id, t.business_day, t.memo, t.kind,
                       i.principal_minor AS amount, i.issued_minor, b.principal_minor AS remaining,
                       i.principal_minor - b.before_refunds_minor AS paid,
                       b.refunded_minor AS refunded, b.net_minor, b.financed_minor,
                       b.interest_minor, b.fee_minor, t.id AS origin_id
                FROM installments i
                JOIN debt_plans d ON d.id = i.plan_id
                JOIN credit_profiles p ON p.account_id = d.account_id
                JOIN v_payable_installments b ON b.installment_id = i.id
                LEFT JOIN transactions t ON t.id = d.origin_id AND t.status = 'posted'
                WHERE NOT EXISTS (SELECT 1 FROM financing_contracts f WHERE f.id=d.id)
                ORDER BY t.business_day, t.occurred_at, t.rowid
                """)
        var pending: [String: [CreditItem]] = [:]
        var billed: [String: [CreditItem]] = [:]
        for row in rows {
            let id: String = row["id"]
            let kind: String? = row["kind"]
            let amount: Int64 = row["amount"]
            let remaining: Int64 = row["remaining"]
            let paid: Int64 = row["paid"]
            let refunded: Int64 = row["refunded"]
            let statementID: String? = row["statement_id"]
            let issued: Int64? = row["issued_minor"]
            guard let origin: String = row["origin_id"], origin == id,
                kind == "expense" || kind == "opening" || kind == "adjustment",
                amount > 0, (0...amount).contains(remaining), (0...amount).contains(refunded),
                (0...(amount - remaining)).contains(paid),
                row["interest_minor"] as Int64 == 0, row["fee_minor"] as Int64 == 0
            else { throw LedgerError.inconsistentData }
            let billable = statementID == nil ? remaining : issued ?? amount
            let item = CreditItem(
                id: id, businessDay: row["business_day"], memo: kind == "adjustment" ? "欠款校准" : row["memo"],
                isOpening: kind == "opening", amountFen: billable, remainingFen: remaining,
                paidFen: paid, refundedFen: refunded, financedFen: row["financed_minor"])
            histories[row["account_id"]]?.positions.append(
                .init(item: item, statement: statementID, net: row["net_minor"]))
            if let statementID {
                billed[statementID, default: []].append(item)
            } else {
                guard paid == 0 else { throw LedgerError.inconsistentData }
                if remaining > 0 { pending[row["account_id"], default: []].append(item) }
            }
        }
        var statements: [String: [CreditStatement]] = [:]
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT s.*, coalesce((
                    SELECT sum(x.amount_minor) FROM financing_contracts f JOIN financing_sources x ON x.plan_id=f.id
                    WHERE f.source_id=s.id AND f.kind='statement' AND f.cancelled_by IS NULL
                ),0) AS financed, EXISTS(
                    SELECT 1 FROM installments i JOIN v_posted_lines p ON p.installment_id=i.id
                    WHERE i.statement_id=s.id AND p.transaction_kind='repayment'
                ) AS has_payment FROM credit_statements s ORDER BY closes_on DESC
                """)
        {
            let id: String = row["id"]
            let items = billed[id] ?? []
            let amount: Int64 = row["reported_minor"]
            guard amount > 0, try items.total(\.amountFen) == amount else { throw LedgerError.inconsistentData }
            let remaining = try items.total(\.remainingFen)
            let paid = try items.total(\.paidFen)
            _ = try sumFen(paid, remaining)
            statements[row["account_id"], default: []].append(
                CreditStatement(
                    id: id, closesOn: row["closes_on"], dueOn: row["due_on"],
                    amountFen: amount, remainingFen: remaining, items: items,
                    hasPaymentHistory: row["has_payment"], paidFen: paid,
                    refundedFen: try items.total(\.refundedFen), financedFen: row["financed"]))
        }
        return try profiles.map { row in
            let id: String = row["id"]
            let items = pending[id] ?? []
            let unbilled = try items.total(\.amountFen)
            let bills = statements[id] ?? []
            let installments: Int64 = row["installment_principal"]
            let owed = try bills.reduce(sumFen(unbilled, installments)) { try sumFen($0, $1.remainingFen) }
            guard let kind = AccountKind(rawValue: row["kind"]), let openingDay: String = row["known_from"],
                let balance: Int64 = row["balance_minor"], balance != Int64.min, max(0, balance) == owed,
                let difference: Int64 = row["difference_minor"], difference == 0,
                let close: Int = row["statement_day"], let pay: Int = row["payment_day"]
            else { throw LedgerError.inconsistentData }
            return CreditAccount(
                id: id, name: row["name"], kind: kind, openingDay: openingDay, limitFen: row["credit_limit_minor"],
                statementDay: close, paymentDay: pay, payFromID: row["pay_from_id"],
                outstandingFen: owed, unbilledFen: unbilled, unbilled: items, statements: bills,
                openingThrough: row["opening_through"], creditBalanceFen: max(0, -balance),
                history: histories[id] ?? CreditHistory(), heldFen: row["held"],
                pendingExpenseFen: row["pending_expense"], installmentFen: installments)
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
