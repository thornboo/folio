import Foundation
import GRDB

extension LedgerStore {
    /// All results see the same SQLite snapshot.
    func snapshot(on date: Date = Date()) async throws -> LedgerSnapshot {
        try await queue.read { db in try Self.snapshot(db, on: date) }
    }

    static func snapshot(_ db: Database, on date: Date) throws -> LedgerSnapshot {
        let today = BusinessDay.local(date)
        let accounts = try Self.cashAccounts(db)
        let cash = try Int64.fetchOne(db, sql: "SELECT cash_minor FROM v_available_cash")
        var entries = try ManualJournal.entries(db)
        guard let horizon = PlanningWindow(today: today, cadence: .rolling, rollingDays: 90) else {
            throw PlanningError.invalidDate
        }
        let expenses = try entries.lazy.filter { $0.businessDay == today }.reduce(Int64(0)) {
            try sumFen($0, $1.expenseFen)
        }
        let imports = try ImportQueries.inbox(db)
        try LegacyQueries.attachOrigins(db, to: &entries)
        let merchants = try MerchantQueries.apply(db, entries: &entries, imports: imports)
        try BatchCorrectionQueries.apply(db, entries: &entries)
        let savings = try SavingsQueries.book(
            db, today: today, entries: entries, accounts: accounts, hasPending: !imports.pending.isEmpty)
        let plan = try PlanningQueries.plan(db, today: today, cash: cash, accounts: accounts, entries: entries)
        return LedgerSnapshot(
            accounts: accounts, creditAccounts: try CreditQueries.accounts(db), entries: entries, cashFen: cash,
            todayExpenseFen: expenses,
            imports: imports,
            wishes: try WishQueries.all(db),
            savings: savings,
            plan: plan,
            expenseCategories: try ManualJournal.expenseCategories(db),
            incomeCategories: try ManualJournal.categories(db, kind: .income),
            legacyBatches: try LegacyQueries.batches(db),
            balanceChecks: try BalanceQueries.checks(db), fundItems: try FundQueries.items(db),
            financingPlans: try FinancingQueries.plans(db),
            plannedIncomes: try PlanningQueries.incomes(db, before: horizon.endExclusive, entries: entries),
            projects: try Self.projects(db),
            budgets: try BudgetQueries.all(db, today: today),
            subscriptions: try SubscriptionQueries.all(db, bills: plan.bills),
            merchants: merchants, batchCorrections: try BatchCorrectionQueries.receipts(db))
    }

    /// The payment form and the write transaction must agree on funds held by this account.
    static func cashAccounts(_ db: Database, matching id: String? = nil) throws -> [LedgerAccount] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT a.id, a.name, a.kind, a.known_from, a.opening_through, b.balance_minor,
                       (SELECT COALESCE(sum(amount_minor),0) FROM holds
                        WHERE account_id=a.id AND ended_at IS NULL) AS held
                FROM accounts a JOIN v_account_balances b ON b.account_id = a.id
                WHERE a.archived_at IS NULL AND a.is_spendable=1 AND (? IS NULL OR a.id=?)
                ORDER BY a.rowid
                """, arguments: [id, id]
        ).map { row in
            guard let kind = AccountKind(rawValue: row["kind"]),
                let balance: Int64 = row["balance_minor"], let day: String = row["known_from"]
            else { throw LedgerError.inconsistentData }
            return LedgerAccount(
                id: row["id"], name: row["name"], kind: kind, balanceFen: balance, heldFen: row["held"],
                openingDay: day, openingThrough: row["opening_through"]
            )
        }
    }
}

/// Repayments and collections have one cash line and any number of allocations.
/// Read the actual amount once, and keep principal separate from reporting costs.
enum ManualJournal {
    private static let categoryPath = "coalesce(parent.name || ' / ', '') || c.name"

    static func expenseCategories(_ db: Database) throws -> [LedgerCategory] {
        try categories(db, kind: .expense)
    }

    static func categories(_ db: Database, kind: EntryKind) throws -> [LedgerCategory] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT c.id, \(categoryPath) AS path FROM categories c
                LEFT JOIN categories parent ON parent.id=c.parent_id
                WHERE c.kind=? AND c.archived_at IS NULL
                    AND (c.parent_id IS NULL OR (parent.kind=c.kind AND parent.archived_at IS NULL))
                ORDER BY path, c.id
                """, arguments: [kind.rawValue]
        ).map { LedgerCategory(id: $0["id"], path: $0["path"]) }
    }

    /// A refund reduces its original day's expense, even when money comes back later.
    private static let returnedAmount = """
        COALESCE((SELECT sum(fp.amount_minor) FROM transactions f
                  JOIN postings fp ON fp.transaction_id=f.id AND fp.amount_minor>0
                  WHERE f.related_id=t.id AND f.status='posted' AND f.kind='refund'
                    AND NOT EXISTS (SELECT 1 FROM transactions r
                                    WHERE r.related_id=f.id AND r.kind='reversal' AND r.status='posted')),0)
        """

    static func spending(_ db: Database, on day: String) throws -> Int64 {
        try entries(db, on: day).reduce(Int64(0)) { try sumFen($0, $1.expenseFen) }
    }

    static func entries(_ db: Database, id: String? = nil, on day: String? = nil) throws -> [LedgerEntry] {
        var sql = """
            SELECT t.id, t.kind, t.business_day, t.occurred_at, t.memo, t.channel,
                   EXISTS(SELECT 1 FROM source_links l WHERE l.transaction_id=t.id AND l.created_entry=1)
                       AS created_from_statement,
                   EXISTS(SELECT 1 FROM source_links l WHERE l.transaction_id=t.id) AS has_sources,
                   EXISTS(SELECT 1 FROM fund_events e WHERE e.transaction_id=t.id) AS settles_fund,
                   t.id IN (SELECT expense_id FROM v_fund_progress WHERE kind='refund' AND is_open=1)
                        AS pending_refund,
                   CASE WHEN t.kind='collection' THEN debit.amount_minor ELSE -credit.amount_minor END AS amount,
                   src.id AS account_id, src.name AS account_name,
                   coalesce(m.account_id,dst.id) AS destination_id, coalesce(m.name,dst.name) AS destination_name,
                   m.plan_id, m.kind AS financing_kind, m.principal_minor, m.interest_minor, m.fee_minor,
                   fs.plan_id AS financed_plan, split.id AS split_id, merged.id AS merge_id, merged.name AS merge_name,
                   recovery.id AS recovery_id, recovery.kind AS recovery_kind,
                   \(categoryPath) AS category, undo.occurred_at AS reversed_at, item.statement_id,
                   CASE WHEN t.kind='income' THEN credit.id ELSE debit.id END AS category_posting,
                   d.category_id, d.project_id, d.manually_locked, d.operation_id AS category_operation,
                   (receipt.request_id IS NOT NULL OR automatic.request_id IS NOT NULL) AS agent_assigned,
                   parent.name AS parent_category, c.parent_id AS parent_id,
                   c.archived_at IS NOT NULL OR parent.archived_at IS NOT NULL AS category_archived,
                   bill.id AS bill_id, bill.name AS bill_name, bill.due_on AS bill_due,
                   receiptLink.id AS income_link, income.name AS income_name, receiptLink.due_on AS income_due,
                   g.id AS wish_id, g.name AS wish_name,
                   CASE WHEN t.kind='transfer' THEN coalesce((
                       SELECT sum(s.amount_minor) FROM savings_events s
                       WHERE s.transaction_id=t.id AND s.unlinked_by IS NULL
                   ),0) ELSE 0 END AS savings_linked,
                   t.related_id, \(returnedAmount) AS refunded_minor,
                   (t.business_day < src.known_from OR
                    (t.business_day = src.known_from AND t.occurred_at <= src.opening_through)) AS historical
            FROM transactions t
            JOIN operations o ON o.id = t.operation_id AND o.actor = 'user' AND o.action = 'record'
            JOIN postings debit ON debit.rowid = (
                SELECT p.rowid FROM postings p WHERE p.transaction_id = t.id AND p.amount_minor > 0 LIMIT 1
            )
            JOIN postings credit ON credit.rowid = (
                SELECT p.rowid FROM postings p WHERE p.transaction_id = t.id AND p.amount_minor < 0 LIMIT 1
            )
            LEFT JOIN v_financing_movements m ON m.transaction_id=t.id
            LEFT JOIN v_financed_sources fs ON fs.source_id=t.id
            LEFT JOIN expense_splits split ON split.expense_id=t.id AND split.retired_by IS NULL
            LEFT JOIN v_expense_groups merged ON merged.expense_id=t.id
            LEFT JOIN v_expense_recoveries recovery ON recovery.transaction_id=t.id
            LEFT JOIN income_occurrences receiptLink ON receiptLink.transaction_id=t.id AND receiptLink.reopened_by IS NULL
            LEFT JOIN income_plans income ON income.id=receiptLink.plan_id
            JOIN accounts src ON src.id = CASE WHEN t.kind IN ('income','refund','collection','loan_draw')
                                               THEN debit.account_id ELSE credit.account_id END
            LEFT JOIN accounts dst ON dst.id = debit.account_id AND t.kind IN ('transfer','repayment')
            LEFT JOIN installments item ON item.id = CASE WHEN t.kind = 'repayment' THEN debit.installment_id
                                                          WHEN t.kind = 'expense' THEN t.id END
            LEFT JOIN posting_details d ON d.posting_id = CASE WHEN t.kind = 'income' THEN credit.id ELSE debit.id END
            LEFT JOIN categories c ON c.id = d.category_id
            LEFT JOIN categories parent ON parent.id = c.parent_id
            LEFT JOIN agent_receipts receipt ON receipt.request_id=d.operation_id AND receipt.kind='classify'
            LEFT JOIN agent_rule_receipts automatic ON automatic.request_id=d.operation_id
            LEFT JOIN goal_purchases w ON w.transaction_id=t.id AND w.unlinked_by IS NULL
            LEFT JOIN goals g ON g.id=w.goal_id
            LEFT JOIN cash_commitments bill ON bill.id = (
                SELECT min(id) FROM cash_commitments WHERE settled_by=t.id AND direction='out'
            )
            LEFT JOIN transactions undo ON undo.related_id = t.id AND undo.kind = 'reversal' AND undo.status = 'posted'
            WHERE t.status='posted' AND t.id=o.id
              AND (t.kind IN ('expense','income','transfer','repayment','refund') OR m.plan_id IS NOT NULL)
            """
        var arguments: StatementArguments = []
        if let id {
            sql += " AND t.id = ?"
            arguments = [id]
        }
        if let day {
            sql += " AND t.business_day = ?"
            arguments += [day]
        }
        sql += " ORDER BY t.occurred_at DESC, t.rowid DESC"
        // Decode before advancing the cursor. Avoid retaining a second copy
        // of every column while a multi-year ledger is materialized.
        let rows = try Row.fetchCursor(db, sql: sql, arguments: arguments).map { row -> LedgerEntry in
            guard let kind = EntryKind(rawValue: row["kind"]) else { throw LedgerError.inconsistentData }
            let draft = EntryDraft(
                kind: kind, amountFen: row["amount"], accountID: row["account_id"],
                destinationID: row["destination_id"], channel: row["channel"],
                memo: row["memo"], category: row["category"])
            let reversed: Int64? = row["reversed_at"]
            let seconds: Int64 = row["occurred_at"]
            let operation: String? = row["category_operation"]
            let classification = LedgerClassification(
                postingID: row["category_posting"], categoryID: row["category_id"],
                operationID: operation, projectID: row["project_id"],
                locked: row["manually_locked"] ?? false, exists: operation != nil,
                agentAssigned: row["agent_assigned"], parentName: row["parent_category"], parentID: row["parent_id"],
                archived: row["category_archived"])
            let movement: FinancingMovement? = try (row["plan_id"] as String?).map { planID in
                guard let kind = FinancingKind(rawValue: row["financing_kind"]) else {
                    throw LedgerError.inconsistentData
                }
                return FinancingMovement(
                    planID: planID, kind: kind, principalFen: row["principal_minor"],
                    interestFen: row["interest_minor"], feeFen: row["fee_minor"])
            }
            return LedgerEntry(
                id: row["id"], draft: draft, accountName: row["account_name"],
                destinationName: row["destination_name"],
                occurredAt: Date(timeIntervalSince1970: TimeInterval(seconds)),
                businessDay: row["business_day"],
                reversedAt: reversed.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                statementID: row["statement_id"],
                linkedBill: (row["bill_id"] as String?).map {
                    .init(id: $0, name: row["bill_name"], dueOn: row["bill_due"])
                }, originalExpenseID: row["related_id"], refundedFen: row["refunded_minor"],
                historical: row["historical"] ?? false,
                linkedWish: (row["wish_id"] as String?).map { .init(id: $0, name: row["wish_name"]) },
                savingsLinkedFen: row["savings_linked"],
                classification: kind == .expense || kind == .income ? classification : nil,
                settlesFund: row["settles_fund"], hasPendingRefund: row["pending_refund"],
                financing: movement, financedPlanID: row["financed_plan"],
                linkedIncome: (row["income_link"] as String?).map {
                    .init(id: $0, name: row["income_name"], dueOn: row["income_due"])
                }, splitID: row["split_id"], mergeID: row["merge_id"], mergeName: row["merge_name"],
                recoveryID: row["recovery_id"],
                recoveryKind: (row["recovery_kind"] as String?).flatMap(ExpensePartKind.init(rawValue:)),
                createdFromStatement: row["created_from_statement"], hasSourceHistory: row["has_sources"])
        }
        var result = try Array(rows)
        try ExpenseQueries.hydrate(db, entries: &result, id: id, day: day)
        return result
    }
}
