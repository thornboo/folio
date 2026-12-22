import Foundation
import GRDB

extension FinancingPaymentMode {
    fileprivate var code: String {
        switch self {
        case .scheduled: "scheduled"
        case .principalOnly: "principal"
        case .payoff: "payoff"
        }
    }

    fileprivate func verifyRetry(
        _ db: Database, id: String, plan: String, cash: String, amount: Int64, seconds: Int64?
    ) throws {
        if amount == 0 {
            guard
                let time = try Int64.fetchOne(
                    db, sql: "SELECT occurred_at FROM financing_waivers WHERE id=? AND plan_id=?",
                    arguments: [id, plan]),
                seconds == nil || time == seconds
            else { throw LedgerError.mismatchedRetry }
            return
        }
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT m.*, t.occurred_at, p.mode FROM v_financing_movements m
                    JOIN transactions t ON t.id=m.transaction_id JOIN financing_payments p ON p.id=t.id
                    WHERE p.id=? AND p.plan_id=? AND m.cash_id=? AND p.mode=?
                    """, arguments: [id, plan, cash, code]),
            try sumFen(row["principal_minor"], row["interest_minor"], row["fee_minor"]) == amount,
            seconds == nil || seconds == row["occurred_at"] as Int64
        else { throw LedgerError.mismatchedRetry }
        if case .payoff(let interest, let fee) = self,
            interest != row["interest_minor"] as Int64 || fee != row["fee_minor"] as Int64
        {
            throw LedgerError.mismatchedRetry
        }
    }
}

extension LedgerStore {
    /// Record a real payment or collection. All components share the same cash posting.
    @discardableResult
    func payFinancing(
        planID: String, accountID: String, amountFen: Int64, mode: FinancingPaymentMode = .scheduled,
        requestID: UUID = UUID(), date: Date? = nil
    ) async throws -> String {
        guard amountFen > 0 || (amountFen == 0 && mode == .payoff(interestFen: 0, feeFen: 0)) else {
            throw FinancingError.invalidPayment
        }
        let command = try LedgerCommand(requestID, date: date ?? Date())
        return try await queue.write { db in
            if try command.alreadyApplied(db) {
                try mode.verifyRetry(
                    db, id: command.id, plan: planID, cash: accountID, amount: amountFen,
                    seconds: date == nil ? nil : command.seconds)
                return command.id
            }
            let plan = try FinancingQueries.plan(db, id: planID)
            guard !plan.isPaid else { throw FinancingError.planChanged }
            guard command.day >= (plan.payments.first?.businessDay ?? plan.businessDay),
                command.seconds >= (plan.payments.first?.seconds ?? plan.startedAt)
            else { throw FinancingError.invalidDate }
            if amountFen == 0 {
                guard plan.kind.isCredit && plan.remainingPrincipalFen == 0 else { throw FinancingError.invalidPayment }
                try command.start(db, action: "plan")
                try db.execute(
                    sql: "INSERT INTO financing_waivers(id,plan_id,business_day,occurred_at) VALUES (?,?,?,?)",
                    arguments: [command.id, planID, command.day, command.seconds])
                try command.allocate(db, plan: plan, amount: 0, mode: mode)
                return command.id
            }
            try command.checkAccount(accountID, in: db)
            let incoming = plan.kind.isReceivable
            if !incoming { try command.requireFunds(db, account: accountID, amount: amountFen) }

            try command.start(db, action: "record")
            try command.beginJournal(db, kind: incoming ? "collection" : "repayment", memo: plan.name)
            try db.execute(
                sql: "INSERT INTO financing_payments(id,plan_id,mode) VALUES (?,?,?)",
                arguments: [command.id, planID, mode.code])
            try command.insertLine(db, account: accountID, amount: incoming ? amountFen : -amountFen)
            try command.allocate(db, plan: plan, amount: amountFen, mode: mode)
            try command.post(db)
            if !incoming { try command.consumeDebtReserves(db) }
            try FinancingQueries.checkCoverage(db, account: plan.accountID)
            return command.id
        }
    }

    @discardableResult
    func reverseFinancingPayment(_ payment: FinancingPayment, requestID: UUID = UUID()) async throws -> String {
        if !payment.isWaiver { return try await reverse(transactionID: payment.id, requestID: requestID) }
        let command = try LedgerCommand(requestID, date: Date())
        return try await queue.write { db in
            guard
                let planID = try String.fetchOne(
                    db, sql: "SELECT plan_id FROM financing_waivers WHERE id=?", arguments: [payment.id])
            else { throw FinancingError.planChanged }
            if try command.alreadyApplied(db) {
                guard
                    try String.fetchOne(db, sql: "SELECT undo_of FROM operations WHERE id=?", arguments: [command.id])
                        == payment.id
                else { throw LedgerError.mismatchedRetry }
                return command.id
            }
            let plan = try FinancingQueries.plan(db, id: planID)
            guard plan.payments.first == payment else { throw FinancingError.latestFirst }
            try command.start(db, action: "undo", undoOf: payment.id)
            try command.reverseCharges(db, original: payment.id)
            return command.id
        }
    }
}

extension LedgerCommand {
    fileprivate func allocate(
        _ db: Database, plan: FinancingPlan, amount: Int64, mode: FinancingPaymentMode
    ) throws {
        var remaining = amount
        var quote: (interest: Int64, fee: Int64)?
        switch mode {
        case .scheduled:
            guard amount <= plan.remainingFen else { throw FinancingError.invalidPayment }
        case .principalOnly:
            guard amount <= plan.remainingPrincipalFen,
                amount < plan.remainingPrincipalFen || amount == plan.remainingFen
            else { throw FinancingError.invalidPayment }
        case .payoff(let interest, let fee):
            guard (try? sumFen(plan.remainingPrincipalFen, interest, fee)) == amount else {
                throw FinancingError.invalidPayment
            }
            quote = (interest, fee)
        }

        let incoming = plan.kind.isReceivable
        let last = plan.periods.last { $0.remainingFen > 0 }?.sequence
        for period in plan.periods where period.remainingFen > 0 {
            // A payoff uses the lender's actual quote. Keep original charges and
            // journal the difference, including waived future costs, for exact undo.
            var interest = period.interestFen
            var fee = period.feeFen
            if let costs = quote {
                interest = period.sequence == last ? costs.interest : min(interest, costs.interest)
                fee = period.sequence == last ? costs.fee : min(fee, costs.fee)
                quote = (costs.interest - interest, costs.fee - fee)
                try adjust(db, period: period.id, component: "interest", delta: interest - period.interestFen)
                try adjust(db, period: period.id, component: "fee", delta: fee - period.feeFen)
            }
            func settle(_ component: String, _ due: Int64) throws {
                let paid = min(due, remaining)
                guard paid > 0 else { return }
                let account =
                    component == "principal"
                    ? plan.accountID : try counterpart(db, kind: incoming ? .income : .expense)
                try insertLine(
                    db, account: account, amount: incoming ? -paid : paid, principalFor: period.id, component: component
                )
                remaining -= paid
            }
            if mode != .principalOnly {
                try settle("interest", interest)
                try settle("fee", fee)
            }
            try settle("principal", period.principalFen)
            if remaining == 0 && quote == nil { break }
        }
        guard remaining == 0 else { throw FinancingError.invalidPayment }
    }

    private func adjust(_ db: Database, period: String, component: String, delta: Int64) throws {
        guard delta != 0 else { return }
        try db.execute(
            sql: """
                INSERT INTO installment_adjustments(id,operation_id,installment_id,component,amount_minor,reason)
                VALUES (?,?,?,?,?,'提前结清')
                """, arguments: [UUID().uuidString, id, period, component, delta])
    }

    func prepareFinancingUndo(_ db: Database, original: LedgerEntry, movement: FinancingMovement) throws {
        let plan = try FinancingQueries.plan(db, id: movement.planID)
        if original.id == plan.id {
            guard plan.payments.isEmpty else { throw FinancingError.hasPayments }
        } else {
            guard original.id == plan.payments.first?.id else { throw FinancingError.latestFirst }
        }
        if original.kind == .collection || original.kind == .loanDraw {
            try requireFunds(db, account: original.draft.accountID, amount: original.amountFen)
        }
    }

    func finishFinancingUndo(_ db: Database, original: LedgerEntry, movement: FinancingMovement) throws {
        let plan = try FinancingQueries.plan(db, id: movement.planID)
        if original.id == plan.id {
            try cancelContract(db, plan: plan)
        } else {
            // Reverse postings first so removing an extra closing fee cannot create a negative balance.
            try reverseCharges(db, original: original.id)
            try FinancingQueries.checkCoverage(db, account: plan.accountID)
        }
    }

    fileprivate func reverseCharges(_ db: Database, original: String) throws {
        try db.execute(
            sql: """
                INSERT INTO installment_adjustments(id,operation_id,installment_id,component,amount_minor,reason)
                SELECT ? || ':' || id,?,installment_id,component,-amount_minor,'撤销结清'
                FROM installment_adjustments WHERE operation_id=?
                """, arguments: [id, id, original])
    }
}
