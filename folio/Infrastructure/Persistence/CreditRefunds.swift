import Foundation
import GRDB

extension LedgerStore {
    /// A manual return belongs to one credit purchase. The user cannot redirect
    /// it to a cash account or record it independently as income.
    @discardableResult
    func refund(expenseID: String, amountFen: Int64, requestID: UUID = UUID(), date: Date? = nil)
        async throws -> String
    {
        let command = try LedgerCommand(requestID, date: date ?? Date())
        return try await queue.write { db in
            if try command.alreadyApplied(db) {
                guard let saved = try ManualJournal.entries(db, id: command.id).first,
                    saved.kind == .refund, saved.originalExpenseID == expenseID, saved.amountFen == amountFen,
                    date == nil || Int64(saved.occurredAt.timeIntervalSince1970) == command.seconds
                else { throw LedgerError.mismatchedRetry }
                return command.id
            }
            guard let original = try ManualJournal.entries(db, id: expenseID).first else {
                throw LedgerError.unknownEntry
            }
            try Self.postRefund(db, command: command, original: original, amountFen: amountFen)
            return command.id
        }
    }

    /// Both paths resolve the original in the write transaction. Its remaining
    /// refundable amount includes only returns that have not been reversed.
    static func postRefund(
        _ db: Database, command: LedgerCommand, original: LedgerEntry, amountFen: Int64,
        evidence: ImportEvidence? = nil, trackingID: String? = nil, automatic: Bool = false
    ) throws {
        guard original.kind == .expense, !original.isReversed, amountFen > 0,
            amountFen <= original.amountFen - original.refundedFen, command.day >= original.businessDay,
            evidence?.line.dateOnly == true || command.seconds >= Int64(original.occurredAt.timeIntervalSince1970)
        else { throw CreditError.invalidRefund }
        let account = original.draft.accountID
        let kind = try command.checkAccount(account, in: db, allowCredit: true, timing: .refund)
        let pendingID = try FundQueries.refundID(db, expense: original.id)
        guard trackingID == nil || trackingID == pendingID,
            kind.isCredit || evidence != nil || trackingID != nil
        else { throw CreditError.invalidRefund }
        let pending = try pendingID.map { try FundQueries.open(db, id: $0, on: command.day) }
        if let pending, amountFen > pending.remainingFen { throw FundError.invalidSettlement }
        if let evidence {
            guard evidence.canRefund(original), evidence.line.amountFen == amountFen else {
                throw ImportError.invalidChoice
            }
            guard
                try evidence.potentialReturn(
                    for: original, in: ManualJournal.entries(db), linked: ImportQueries.inbox(db).linked) == nil
            else { throw ImportError.possibleReturn }
        }
        try command.start(db, action: "record")
        try command.beginJournal(
            db, kind: "refund", channel: evidence?.source.name ?? original.channel,
            memo: evidence?.line.merchant ?? original.memo, related: original.id)
        try command.insertLine(db, account: account, amount: amountFen)
        try command.insertLine(db, account: counterpart(db, kind: .expense), amount: -amountFen)
        try command.post(db, on: original.businessDay)
        if let pending {
            try FundQueries.append(
                db, item: pending, command: command, action: .settled, amount: amountFen,
                transaction: command.id, automatic: automatic)
        }
        if kind.isCredit { _ = try CreditQueries.account(account, in: db) }
    }
}
