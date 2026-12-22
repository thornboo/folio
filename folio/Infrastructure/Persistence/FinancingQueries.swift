import GRDB

extension SpendingPlan.ReservePolicy {
    var storage: (mode: String, periods: Int?) {
        switch self {
        case .currentPeriod: ("current_period", nil)
        case .nextPeriods(let count): ("next_periods", count)
        case .fullPrincipal: ("full_principal", nil)
        }
    }

    init(mode: String, count: Int?) throws {
        switch mode {
        case "current_period": self = .currentPeriod
        case "next_periods":
            guard let count, count > 0 else { throw PlanningError.inconsistentDebt }
            self = .nextPeriods(count)
        case "full_principal": self = .fullPrincipal
        default: throw PlanningError.inconsistentDebt
        }
    }
}

enum FinancingQueries {
    // The quoted amounts never change. Adjustments and actual cash postings
    // change only the balance of each period, not the original contract.
    private static let headers = """
        SELECT f.*, d.name, d.account_id, d.pay_from_id, d.reserve_mode, d.reserve_periods,
               count(i.id) AS period_count, min(i.due_on) AS first_due,
               sum(i.principal_minor) AS principal, sum(i.interest_minor) AS interest, sum(i.fee_minor) AS fee
        FROM financing_contracts f JOIN debt_plans d ON d.id=f.id
        JOIN installments i ON i.plan_id=f.id
        """

    private static func draft(_ row: Row) throws -> FinancingDraft {
        guard let kind = FinancingKind(rawValue: row["kind"]), let cashID: String = row["pay_from_id"] else {
            throw LedgerError.inconsistentData
        }
        let terms = FinancingTerms(
            principalFen: row["principal"], count: row["period_count"], firstDueOn: row["first_due"],
            interestFen: row["interest"], feeFen: row["fee"],
            policy: try .init(mode: row["reserve_mode"], count: row["reserve_periods"]))
        _ = try sumFen(terms.principalFen, terms.interestFen, terms.feeFen)
        return FinancingDraft(
            kind: kind, name: row["name"], cashAccountID: cashID, terms: terms, sourceID: row["source_id"])
    }

    static func verifyRetry(_ db: Database, id: String, input: FinancingDraft, seconds: Int64?) throws {
        guard let row = try Row.fetchOne(db, sql: headers + " WHERE f.id=? GROUP BY f.id", arguments: [id]),
            try draft(row) == input, seconds == nil || seconds == row["started_at"] as Int64
        else { throw LedgerError.mismatchedRetry }
    }

    static func plans(_ db: Database, matching id: String? = nil) throws -> [FinancingPlan] {
        let rows = try Row.fetchAll(
            db,
            sql: headers + """
                 WHERE f.cancelled_by IS NULL AND (? IS NULL OR f.id=?)
                 GROUP BY f.id ORDER BY f.started_at DESC,f.rowid DESC
                """, arguments: [id, id])
        guard !rows.isEmpty else { return [] }
        var periods = [String: [FinancingPeriod]]()
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT i.* FROM v_payable_installments i JOIN financing_contracts f ON f.id=i.plan_id
                WHERE (? IS NULL OR f.id=?) ORDER BY f.id,i.sequence
                """, arguments: [id, id])
        {
            periods[row["plan_id"], default: []].append(
                FinancingPeriod(
                    id: row["installment_id"], sequence: row["sequence"], dueOn: row["due_on"],
                    principalFen: row["principal_minor"], interestFen: row["interest_minor"], feeFen: row["fee_minor"]))
        }
        var payments = [String: [FinancingPayment]]()
        for row in try Row.fetchAll(
            db,
            sql: """
                WITH history AS (
                    SELECT m.transaction_id AS id,m.plan_id,m.cash_id,m.principal_minor,m.interest_minor,m.fee_minor,
                           t.business_day,t.occurred_at
                    FROM v_financing_movements m JOIN transactions t ON t.id=m.transaction_id
                    WHERE m.transaction_id<>m.plan_id AND t.status='posted'
                    UNION ALL
                    SELECT id,plan_id,'',0,0,0,business_day,occurred_at FROM financing_waivers
                )
                SELECT h.* FROM history h JOIN operations o ON o.id=h.id
                WHERE (? IS NULL OR h.plan_id=?) AND NOT EXISTS (SELECT 1 FROM operations u WHERE u.undo_of=o.id)
                ORDER BY h.occurred_at DESC,o.rowid DESC
                """, arguments: [id, id])
        {
            payments[row["plan_id"], default: []].append(
                FinancingPayment(
                    id: row["id"], businessDay: row["business_day"], seconds: row["occurred_at"],
                    cashAccountID: row["cash_id"],
                    principalFen: row["principal_minor"], interestFen: row["interest_minor"], feeFen: row["fee_minor"]))
        }
        return try rows.map { row in
            let id: String = row["id"]
            let input = try draft(row)
            guard let schedule = periods[id], schedule.count == input.terms.count else {
                throw LedgerError.inconsistentData
            }
            _ = try schedule.reduce(Int64.zero) {
                try sumFen($0, $1.principalFen, $1.interestFen, $1.feeFen)
            }
            return FinancingPlan(
                id: id, kind: input.kind, name: input.name, accountID: row["account_id"],
                cashAccountID: input.cashAccountID, sourceID: input.sourceID, businessDay: row["business_day"],
                startedAt: row["started_at"], terms: input.terms, periods: schedule, payments: payments[id] ?? [])
        }
    }

    static func plan(_ db: Database, id: String) throws -> FinancingPlan {
        guard let plan = try plans(db, matching: id).first else { throw FinancingError.planChanged }
        return plan
    }

    static func checkCoverage(_ db: Database, account: String) throws {
        guard
            try Int64.fetchOne(
                db, sql: "SELECT difference_minor FROM v_debt_coverage WHERE account_id=?", arguments: [account]) == 0
        else { throw LedgerError.inconsistentData }
    }
}
