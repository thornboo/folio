import Foundation
import GRDB

extension PlanningQueries {
    /// Both savings and wishes claim room from the same projection under the write lock.
    static func plan(_ db: Database, today: String) throws -> CashPlan {
        let cash = try Int64.fetchOne(db, sql: "SELECT cash_minor FROM v_available_cash")
        return try plan(
            db, today: today, cash: cash, accounts: LedgerStore.cashAccounts(db), entries: ManualJournal.entries(db))
    }

    static func plan(
        _ db: Database, today: String, cash: Int64?, accounts: [LedgerAccount], entries: [LedgerEntry]
    ) throws -> CashPlan {
        guard var window = PlanningWindow(today: today, cadence: .rolling) else { throw PlanningError.invalidDate }
        let savings = try SavingsQueries.total(db)
        var preferences = PlanningSettings()
        var bills: [PlannedBill] = []
        do {
            preferences = try settings(db)
            guard let configured = PlanningWindow(today: today, cadence: preferences.cadence) else {
                throw PlanningError.invalidDate
            }
            window = configured
            guard let horizon = PlanningWindow(today: today, cadence: .rolling, rollingDays: 90) else {
                throw PlanningError.invalidDate
            }
            let expanded = try outstandingBills(db, before: max(horizon.endExclusive, window.endExclusive))
            var next = Set<String>()
            bills = expanded.filter { bill in
                guard let root = bill.seriesID, bill.dueOn >= window.endExclusive else { return true }
                return next.insert(root).inserted
            }
            if bills.contains(where: { CreditCycle.date($0.dueOn, timeZone: .gmt) == nil }) {
                throw PlanningError.invalidDate
            }
            var spent: Int64 = 0
            for entry in entries
            where entry.kind == .expense && entry.businessDay == today && entry.linkedBill == nil {
                for part in entry.expensePortions where part.primary == "餐饮" || part.primary == "交通" {
                    spent = try sumFen(spent, part.amountFen)
                }
            }
            let wishes = try Int64.fetchAll(db, sql: "SELECT reserved_minor FROM v_reserves WHERE purpose='goal'")
                .reduce(0) { try sumFen($0, $1) }
            let schedule = try obligations(db, window: window, protectCredit: preferences.reserveFutureCredit)
            return CashPlan(
                window: window, settings: preferences, cashFen: cash, accounts: accounts,
                bills: bills, payments: schedule.payments, debts: schedule.debts, wishesFen: wishes,
                savingsFen: savings, spentToday: spent, outlookBills: expanded)
        } catch {
            return CashPlan(
                window: window, settings: preferences, cashFen: cash, accounts: accounts, bills: bills,
                savingsFen: savings, issue: error as? PlanningError ?? .unavailable)
        }
    }

    /// Group outstanding installments and confirmed pending charges by their actual or estimated due date.
    private static func obligations(_ db: Database, window: PlanningWindow, protectCredit: Bool) throws
        -> (debts: [SpendingPlan.Debt], payments: [CreditDue])
    {
        if try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS (SELECT 1 FROM v_debt_coverage WHERE kind <> 'receivable' AND difference_minor IS NOT 0)
                """) == true
        {
            throw PlanningError.inconsistentDebt
        }
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT i.*, a.name AS card_name, d.name AS plan_name, d.reserve_mode, d.reserve_periods,
                       f.kind AS financing_kind,
                       sum(i.principal_minor) OVER (PARTITION BY i.plan_id) AS plan_principal,
                       d.pay_from_id, p.pay_from_id AS card_payer, COALESCE(r.reserved_minor,0) AS reserved,
                       (p.account_id IS NOT NULL AND d.id IS d.origin_id AND d.id=i.installment_id) AS ordinary
                FROM v_payable_installments i
                JOIN debt_plans d ON d.id=i.plan_id
                JOIN accounts a ON a.id=i.account_id
                LEFT JOIN credit_profiles p ON p.account_id=i.account_id
                LEFT JOIN financing_contracts f ON f.id=i.plan_id
                LEFT JOIN v_reserves r ON r.plan_id=i.plan_id
                WHERE i.direction='out'
                ORDER BY i.plan_id, i.sequence
                """)
        var debts: [SpendingPlan.Debt] = []
        var grouped: [String: CreditDue] = [:]
        for row in rows {
            let planID: String = row["plan_id"]
            let accountID: String = row["account_id"]
            let ordinary: Bool = row["ordinary"]
            let financing: String? = row["financing_kind"]
            if debts.last?.id != planID {
                var policy = try SpendingPlan.ReservePolicy(mode: row["reserve_mode"], count: row["reserve_periods"])
                if ordinary && protectCredit && policy == .currentPeriod { policy = .fullPrincipal }
                // A refund releases only the effective reserve. Undo restores
                // it without rewriting the original wish or its payment history.
                let reserved: Int64 = row["reserved"]
                let earmark = ordinary || financing != nil ? min(reserved, row["plan_principal"]) : reserved
                debts.append(.init(id: planID, policy: policy, installments: [], earmarkedFen: earmark))
            }
            let principal: Int64 = row["principal_minor"]
            let interest: Int64 = row["interest_minor"]
            let fee: Int64 = row["fee_minor"]
            let amount = try sumFen(principal, interest, fee)
            guard amount > 0 else { continue }
            if financing == "borrow", row["due_on"] as String? == nil {
                // Protect the entire callable amount without inventing a due date or an overdue alert.
                debts[debts.count - 1].earmarkedFen = amount
                debts[debts.count - 1].installments.append(
                    .init(
                        sequence: row["sequence"], dueInWindow: false,
                        principalFen: principal, interestFen: interest, feeFen: fee))
                continue
            }
            guard let due: String = row["due_on"], CreditCycle.date(due, timeZone: .gmt) != nil else {
                throw PlanningError.missingSchedule
            }
            debts[debts.count - 1].installments.append(
                .init(
                    sequence: row["sequence"], dueInWindow: window.includes(due),
                    principalFen: principal, interestFen: interest, feeFen: fee, dueOn: due))
            let statement: String? = row["statement_id"]
            let key = statement.map { "statement.\($0)" } ?? "\(ordinary ? accountID : planID).\(due)"
            var dueItem =
                grouped[key]
                ?? CreditDue(
                    id: key, name: ordinary ? row["card_name"] : row["plan_name"], dueOn: due,
                    payerID: ordinary ? row["card_payer"] : row["pay_from_id"], amountFen: 0,
                    estimated: ordinary && statement == nil, creditID: accountID, statementID: statement,
                    planID: financing == nil ? nil : planID)
            guard dueItem.dueOn == due else { throw PlanningError.inconsistentDebt }
            dueItem.amountFen = try sumFen(dueItem.amountFen, amount)
            grouped[key] = dueItem
        }
        try appendPendingCharges(db, window: window, protectCredit: protectCredit, debts: &debts, grouped: &grouped)
        return (debts, grouped.values.sorted { ($0.dueOn, $0.name, $0.id) < ($1.dueOn, $1.name, $1.id) })
    }

    private static func appendPendingCharges(
        _ db: Database, window: PlanningWindow, protectCredit: Bool,
        debts: inout [SpendingPlan.Debt], grouped: inout [String: CreditDue]
    ) throws {
        let charges = try Row.fetchAll(
            db,
            sql: """
                WITH active AS (\(CreditQueries.activeHoldsSQL))
                SELECT h.*, a.name, p.statement_day, p.payment_day, p.pay_from_id, b.balance_minor,
                       (SELECT max(closes_on) FROM credit_statements WHERE account_id=h.account_id) AS last_close
                FROM active h JOIN accounts a ON a.id=h.account_id
                JOIN credit_profiles p ON p.account_id=h.account_id
                JOIN v_account_balances b ON b.account_id=h.account_id
                WHERE h.charge_day IS NOT NULL AND a.archived_at IS NULL
                ORDER BY h.account_id, h.charge_day, h.started_at, h.id
                """)
        // Allocate each card's remaining surplus once, oldest pending charge first.
        var surplus: [String: Int64] = [:]
        for row in charges {
            let card: String = row["account_id"]
            let amount: Int64 = row["amount_minor"]
            guard let balance: Int64 = row["balance_minor"], balance != .min else {
                throw PlanningError.inconsistentDebt
            }
            let available = surplus[card] ?? max(0, -balance)
            let offset = min(available, amount)
            surplus[card] = available - offset
            let principal = amount - offset
            guard principal > 0 else { continue }
            guard
                let close = CreditCycle.closingDay(
                    for: row["charge_day"], statementDay: row["statement_day"], after: row["last_close"]),
                let due = CreditCycle.dueDay(for: close, paymentDay: row["payment_day"])
            else { throw PlanningError.missingSchedule }
            let id: String = row["id"]
            debts.append(
                .init(
                    id: "pending.\(id)", policy: protectCredit ? .fullPrincipal : .currentPeriod,
                    installments: [
                        .init(sequence: 1, dueInWindow: window.includes(due), principalFen: principal, dueOn: due)
                    ],
                    awaitingSettlement: true))
            let key = "\(card).\(due)"
            var payment =
                grouped[key]
                ?? CreditDue(
                    id: key, name: row["name"], dueOn: due, payerID: row["pay_from_id"], amountFen: 0,
                    estimated: true, creditID: card, statementID: nil)
            payment.amountFen = try sumFen(payment.amountFen, principal)
            grouped[key] = payment
        }
    }
}
