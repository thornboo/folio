import Foundation
import GRDB

extension LedgerStore {
    /// Record an actual payment in the local ledger. The selected statement is the only allocation scope.
    @discardableResult
    func repay(
        statementID: String, from accountID: String, amountFen: Int64, requestID: UUID = UUID(), date: Date? = nil
    ) async throws -> String {
        guard amountFen > 0 else { throw LedgerError.invalidAmount }
        let command = try LedgerCommand(requestID, date: date ?? Date())
        return try await queue.write { db in
            if try command.alreadyApplied(db) {
                guard let existing = try ManualJournal.entries(db, id: command.id).first,
                    existing.kind == .repayment, existing.statementID == statementID,
                    existing.draft.accountID == accountID, existing.amountFen == amountFen,
                    date == nil || Int64(existing.occurredAt.timeIntervalSince1970) == command.seconds
                else { throw LedgerError.mismatchedRetry }
                return command.id
            }
            try Self.postRepayment(
                db, command: command, statementID: statementID, from: accountID, amountFen: amountFen)
            return command.id
        }
    }

    static func postRepayment(
        _ db: Database, command: LedgerCommand, statementID: String, from accountID: String, amountFen: Int64,
        dateOnly: Bool = false
    ) throws {
        let (card, statement) = try CreditQueries.statement(statementID, in: db)
        guard command.day >= statement.closesOn else { throw CreditError.invalidStatementDates }
        let payable = try card.payable(statement, on: command.day, through: dateOnly ? .max : command.seconds)
        guard amountFen > 0, amountFen <= (try payable.total(\.remainingFen)) else {
            throw CreditError.invalidRepayment
        }
        guard let source = try Self.cashAccounts(db, matching: accountID).first else {
            throw CreditError.invalidPayer
        }
        guard !source.includesInOpening(day: command.day, seconds: command.seconds),
            !card.includesInOpening(day: command.day, seconds: command.seconds)
        else { throw LedgerError.beforeOpening }
        guard amountFen <= source.availableToPayFen else { throw CreditError.insufficientFunds }

        try command.start(db, action: "record")
        try command.beginJournal(db, kind: "repayment")
        var left = amountFen
        for item in payable where item.remainingFen > 0 {
            let allocated = min(left, item.remainingFen)
            try command.insertLine(db, account: card.id, amount: allocated, principalFor: item.id)
            left -= allocated
            if left == 0 { break }
        }
        guard left == 0 else { throw LedgerError.inconsistentData }
        try command.insertLine(db, account: accountID, amount: -amountFen)
        try command.post(db)
        try command.consumeDebtReserves(db)
        let updated = try CreditQueries.account(card.id, in: db)
        let before = card.outstandingFen - card.creditBalanceFen
        let (expected, overflow) = before.subtractingReportingOverflow(amountFen)
        guard !overflow, updated.outstandingFen - updated.creditBalanceFen == expected,
            let bill = updated.statements.first(where: { $0.id == statementID }),
            bill.paidFen == (try sumFen(statement.paidFen, amountFen))
        else { throw LedgerError.inconsistentData }
    }
}

extension LedgerCommand {
    /// Ordinary policy reserves are computed. Only actual earmarks need a compensating event.
    fileprivate func consumeDebtReserves(_ db: Database) throws {
        try db.execute(
            sql: """
                INSERT INTO reserve_events(id,operation_id,purpose,plan_id,amount_minor,transaction_id)
                SELECT ? || ':' || i.plan_id, ?, 'debt', i.plan_id, -min(sum(p.amount_minor),r.reserved_minor), ?
                FROM postings p JOIN installments i ON p.installment_id=i.id
                JOIN v_reserves r ON r.plan_id=i.plan_id
                WHERE p.transaction_id=? AND r.reserved_minor>0
                GROUP BY i.plan_id
                """, arguments: [id, id, id, id])
    }

    func restoreDebtReserves(_ db: Database, repayment: String) throws {
        try db.execute(
            sql: """
                INSERT INTO reserve_events(id,operation_id,purpose,plan_id,amount_minor,transaction_id)
                SELECT ? || ':' || plan_id, ?, 'debt', plan_id, -amount_minor, ?
                FROM reserve_events
                WHERE operation_id=? AND transaction_id=? AND purpose='debt' AND amount_minor<0
                """, arguments: [id, id, id, repayment, repayment])
    }
}
