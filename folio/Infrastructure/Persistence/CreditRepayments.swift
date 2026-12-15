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
            let (card, statement) = try CreditQueries.statement(statementID, in: db)
            guard command.day >= statement.closesOn else { throw CreditError.invalidStatementDates }
            guard amountFen <= statement.remainingFen else { throw CreditError.invalidRepayment }
            try command.checkAccount(accountID, in: db)
            guard
                let source = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT balance_minor, (SELECT COALESCE(sum(amount_minor),0) FROM holds
                          WHERE account_id=b.account_id AND ended_at IS NULL) AS held
                        FROM v_account_balances b WHERE account_id=? AND is_spendable=1
                        """, arguments: [accountID]), let balance: Int64 = source["balance_minor"]
            else {
                throw CreditError.invalidPayer
            }
            let held: Int64 = source["held"]
            guard balance >= held, balance - held >= amountFen else { throw CreditError.insufficientFunds }

            try command.start(db, action: "record")
            try command.beginJournal(db, kind: "repayment")
            var left = amountFen
            for item in statement.items where item.remainingFen > 0 {
                let allocated = min(left, item.remainingFen)
                try command.insertLine(db, account: card.id, amount: allocated, principalFor: item.id)
                left -= allocated
                if left == 0 { break }
            }
            guard left == 0 else { throw LedgerError.inconsistentData }
            try command.insertLine(db, account: accountID, amount: -amountFen)
            try command.post(db)
            let updated = try CreditQueries.account(card.id, in: db)
            guard updated.outstandingFen == card.outstandingFen - amountFen,
                updated.statements.first(where: { $0.id == statementID })?.remainingFen == statement.remainingFen
                    - amountFen
            else { throw LedgerError.inconsistentData }
            return command.id
        }
    }
}
