import Foundation
import GRDB

extension LedgerStore {
    /// Capture an existing purchase/bill or the actual disbursement of a loan.
    /// A conversion never moves cash and never posts another expense.
    @discardableResult
    func createFinancing(_ draft: FinancingDraft, requestID: UUID = UUID(), date: Date? = nil) async throws -> String {
        guard let name = cleaned(draft.name) else { throw LedgerError.invalidName }
        let command = try LedgerCommand(requestID, date: date ?? Date())
        let input = FinancingDraft(
            kind: draft.kind, name: name, cashAccountID: draft.cashAccountID, terms: draft.terms,
            sourceID: draft.sourceID)
        let schedule = try input.terms.schedule()
        guard input.kind.isCredit == (input.sourceID != nil),
            !input.kind.isCredit || schedule.count > 1,
            input.terms.firstDueOn != nil || input.kind == .borrow || input.kind == .lend
        else { throw FinancingError.invalidTerms }
        if let due = input.terms.firstDueOn, due < command.day { throw FinancingError.invalidDate }

        return try await queue.write { db in
            if try command.alreadyApplied(db) {
                try FinancingQueries.verifyRetry(
                    db, id: command.id, input: input, seconds: date == nil ? nil : command.seconds)
                return command.id
            }
            try command.checkAccount(input.cashAccountID, in: db)
            let accountID: String
            let sources: [CreditItem]
            if let source = input.sourceID {
                (accountID, sources) = try command.creditSource(db, input: input, source: source)
                try command.start(db, action: "plan")
            } else {
                sources = []
                accountID = try command.disburse(db, input: input)
            }
            try command.installContract(db, input: input, account: accountID, schedule: schedule, sources: sources)
            try FinancingQueries.checkCoverage(db, account: accountID)
            if input.kind.isCredit { _ = try CreditQueries.account(accountID, in: db) }
            return command.id
        }
    }

    @discardableResult
    func cancelFinancing(planID: String, requestID: UUID = UUID()) async throws -> String {
        let command = try LedgerCommand(requestID, date: Date())
        return try await queue.write { db in
            if try command.alreadyApplied(db) {
                guard
                    try String.fetchOne(
                        db, sql: "SELECT cancelled_by FROM financing_contracts WHERE id=?", arguments: [planID]
                    ) == command.id
                else { throw LedgerError.mismatchedRetry }
                return command.id
            }
            let plan = try FinancingQueries.plan(db, id: planID)
            guard plan.payments.isEmpty else { throw FinancingError.hasPayments }
            if plan.kind.isCredit {
                try command.start(db, action: "undo", undoOf: planID)
                try command.cancelContract(db, plan: plan)
                _ = try CreditQueries.account(plan.accountID, in: db)
            } else {
                // The disbursement is the opening transaction of the plan. Undo both together.
                try Self.reverseEntry(db, command: command, transactionID: planID)
            }
            return command.id
        }
    }
}

extension LedgerCommand {
    fileprivate func creditSource(_ db: Database, input: FinancingDraft, source: String) throws -> (
        String, [CreditItem]
    ) {
        let items: [CreditItem]
        let accountID: String
        if input.kind == .purchase {
            guard let entry = try ManualJournal.entries(db, id: source).first,
                entry.kind == .expense, !entry.historical, !entry.isReversed, entry.financedPlanID == nil,
                entry.statementID == nil, Int64(entry.occurredAt.timeIntervalSince1970) <= seconds
            else { throw FinancingError.invalidSource }
            accountID = entry.draft.accountID
            let card = try CreditQueries.account(accountID, in: db)
            items = card.unbilled.filter { $0.id == source && !$0.isOpening }
        } else {
            let (card, bill) = try CreditQueries.statement(source, in: db)
            guard bill.closesOn <= day, bill.financedFen == 0 else { throw FinancingError.invalidSource }
            accountID = card.id
            items = bill.items.filter { $0.remainingFen > 0 }
        }
        guard !items.isEmpty, items.allSatisfy({ $0.businessDay <= day && $0.financedFen == 0 }),
            try items.total(\.remainingFen) == input.terms.principalFen
        else { throw FinancingError.invalidSource }
        // Never move amounts that depend on a later payment or refund into an earlier contract.
        if try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS (
                    SELECT 1 FROM v_posted_lines p
                    WHERE p.account_id=? AND p.occurred_at>? AND p.transaction_kind IN ('repayment','refund','adjustment')
                      AND NOT EXISTS (SELECT 1 FROM transactions r WHERE r.related_id=p.transaction_id
                                      AND r.kind='reversal' AND r.status='posted')
                )
                """, arguments: [accountID, seconds]) == true
        {
            throw FinancingError.invalidDate
        }
        return (accountID, items)
    }

    fileprivate func disburse(_ db: Database, input: FinancingDraft) throws -> String {
        let kind: AccountKind
        switch input.kind {
        case .consumer: kind = .consumerLoan
        case .borrow: kind = .personalPayable
        case .lend: kind = .receivable
        default: throw FinancingError.invalidSource
        }
        let amount = input.terms.principalFen
        if input.kind.isReceivable { try requireFunds(db, account: input.cashAccountID, amount: amount) }
        try start(db, action: "record")
        let account = "loan.\(id)"
        try db.execute(
            sql: "INSERT INTO accounts(id,name,kind,known_from) VALUES (?,?,?,?)",
            arguments: [account, input.name, kind.rawValue, day])
        if input.kind == .borrow || input.kind == .lend {
            try db.execute(sql: "INSERT INTO parties(id,name,kind) VALUES (?,?,'person')", arguments: [id, input.name])
        }
        let cash = input.kind.isReceivable ? -amount : amount
        try beginJournal(db, kind: input.kind.isReceivable ? "loan_out" : "loan_draw", memo: input.name)
        try insertLine(db, account: input.cashAccountID, amount: cash)
        try insertLine(db, account: account, amount: -cash)
        try post(db)
        return account
    }

    fileprivate func installContract(
        _ db: Database, input: FinancingDraft, account: String, schedule: [FinancingPeriod], sources: [CreditItem]
    ) throws {
        let person = input.kind == .borrow || input.kind == .lend
        let policy = input.terms.policy.storage
        try db.execute(
            sql: """
                INSERT INTO debt_plans(id,account_id,counterparty_id,name,origin_id,pay_from_id,reserve_mode,reserve_periods)
                VALUES (?,?,?,?,?,?,?,?)
                """,
            arguments: [
                id, account, person ? id : nil, input.name, input.kind.isCredit ? nil : id,
                input.cashAccountID, policy.mode, policy.periods,
            ])
        try db.execute(
            sql: "INSERT INTO financing_contracts(id,kind,source_id,business_day,started_at) VALUES (?,?,?,?,?)",
            arguments: [id, input.kind.rawValue, input.sourceID, day, seconds])
        for period in schedule {
            try db.execute(
                sql: """
                    INSERT INTO installments(id,plan_id,sequence,due_on,principal_minor,interest_minor,fee_minor)
                    VALUES (?,?,?,?,?,?,?)
                    """,
                arguments: [
                    "\(id):\(period.sequence)", id, period.sequence, period.dueOn, period.principalFen,
                    period.interestFen, period.feeFen,
                ])
        }
        for item in sources {
            try db.execute(
                sql: "INSERT INTO financing_sources(plan_id,source_id,amount_minor) VALUES (?,?,?)",
                arguments: [id, item.id, item.remainingFen])
        }
        if !sources.isEmpty {
            // Transfer only actual earmarks (for example, a funded wish). Policy reserves are computed.
            try db.execute(
                sql: """
                    INSERT INTO reserve_events(id,operation_id,purpose,plan_id,amount_minor)
                    SELECT ? || ':' || s.source_id,?,'debt',s.source_id,-min(s.amount_minor,r.reserved_minor)
                    FROM financing_sources s JOIN v_reserves r ON r.plan_id=s.source_id
                    WHERE s.plan_id=? AND r.reserved_minor>0
                    """, arguments: [id, id, id])
            try db.execute(
                sql: """
                    INSERT INTO reserve_events(id,operation_id,purpose,plan_id,amount_minor)
                    SELECT ? || ':reserve',?,'debt',?,-sum(amount_minor) FROM reserve_events
                    WHERE operation_id=? AND purpose='debt' HAVING sum(amount_minor)<0
                    """, arguments: [id, id, id, id])
        }
    }

    func requireFunds(_ db: Database, account: String, amount: Int64) throws {
        guard let cash = try LedgerStore.cashAccounts(db, matching: account).first,
            amount <= cash.availableToPayFen
        else { throw FinancingError.insufficientFunds }
    }

    func cancelContract(_ db: Database, plan: FinancingPlan) throws {
        guard plan.payments.isEmpty else { throw FinancingError.hasPayments }
        try db.execute(
            sql: "UPDATE financing_contracts SET cancelled_by=? WHERE id=? AND cancelled_by IS NULL",
            arguments: [id, plan.id])
        guard db.changesCount == 1 else { throw FinancingError.planChanged }
        if plan.kind.isCredit {
            try db.execute(
                sql: """
                    INSERT INTO reserve_events(id,operation_id,purpose,plan_id,amount_minor)
                    SELECT ? || ':' || plan_id,?,'debt',plan_id,-amount_minor FROM reserve_events
                    WHERE operation_id=? AND purpose='debt'
                    """, arguments: [id, id, plan.id])
        }
        try FinancingQueries.checkCoverage(db, account: plan.accountID)
    }
}
