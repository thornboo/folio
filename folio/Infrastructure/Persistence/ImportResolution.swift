import Foundation
import GRDB

extension LedgerStore {
    func resolveImport(_ event: ImportEvidence, as resolution: ImportResolution, requestID: UUID = UUID()) async throws
    {
        let decision = try LedgerCommand(requestID, date: Date())
        let digest = StatementValues.digest([event.batchID, event.id] + resolution.fields)
        try await queue.write { db in
            if try decision.alreadyApplied(db) {
                let prior = try String.fetchOne(
                    db,
                    sql: """
                        SELECT new_value FROM change_log WHERE operation_id=? AND entity='source_events' AND field='decision'
                        """, arguments: [decision.id])
                guard prior == digest else { throw LedgerError.mismatchedRetry }
                return
            }
            guard let item = try ImportQueries.evidence(db, id: event.id).first,
                item.batchID == event.batchID, item.isPending, item.reason == event.reason
            else { throw ImportError.stale }
            try decision.start(db, action: "match")
            try decision.log(db, entity: "source_events", key: item.id, field: "decision", new: digest)
            if resolution == .ignore {
                try db.execute(sql: "UPDATE source_events SET state='ignored' WHERE id=?", arguments: [item.id])
                return
            }
            guard item.conflictsWith == nil, item.reason != .conflict else { throw ImportError.conflict }
            let transaction: String
            let owner: LedgerCommand
            if case .match(let id) = resolution {
                guard let entry = try ManualJournal.entries(db, id: id).first, item.canMatch(entry)
                else { throw ImportError.invalidChoice }
                transaction = id
                owner = decision
            } else {
                owner = try LedgerCommand(UUID(), date: item.line.date)
                try Self.postResolution(db, command: owner, item: item, as: resolution)
                transaction = owner.id
            }
            try db.execute(
                sql: "UPDATE source_events SET state='accepted' WHERE id=? AND state='pending'", arguments: [item.id])
            guard db.changesCount == 1 else { throw ImportError.stale }
            try owner.linkSource(
                db, eventID: item.id, transactionID: transaction, batch: item.batchID, created: owner.id != decision.id)
        }
    }

    private static func postResolution(
        _ db: Database, command: LedgerCommand, item: ImportEvidence, as resolution: ImportResolution
    ) throws {
        let line = item.line
        switch resolution {
        case .record(let kind, let account, let category, let bill):
            guard item.canRecord,
                (kind == .expense && line.direction != .incoming) || (kind == .income && line.direction != .outgoing)
            else { throw ImportError.invalidChoice }
            let input = EntryDraft(
                kind: kind, amountFen: line.amountFen, accountID: account, channel: item.source.name,
                memo: line.merchant, category: cleaned(category))
            try postEntry(db, command: command, input: input, settling: bill)
        case .transfer(let from, let to):
            guard item.canRecord else { throw ImportError.invalidChoice }
            try postEntry(
                db, command: command,
                input: EntryDraft(
                    kind: .transfer, amountFen: line.amountFen, accountID: from,
                    destinationID: to, channel: item.source.name, memo: line.merchant))
        case .repay(let from, let statement):
            guard line.kind != .refund, line.direction != .incoming || line.kind == .repayment else {
                throw ImportError.invalidChoice
            }
            try postRepayment(db, command: command, statementID: statement, from: from, amountFen: line.amountFen)
        case .refund(let expense):
            guard let original = try ManualJournal.entries(db, id: expense).first, item.canRefund(original) else {
                throw ImportError.invalidChoice
            }
            // Only return cash to the original cash account. A card refund also needs a
            // change to its credit schedule and must not silently become income here.
            let accountID = original.draft.accountID
            try command.checkAccount(accountID, in: db)
            try command.start(db, action: "record")
            try command.beginJournal(
                db, kind: "refund", channel: item.source.name, memo: line.merchant, related: expense)
            try command.insertLine(db, account: accountID, amount: line.amountFen)
            try command.insertLine(db, account: counterpart(db, kind: .expense), amount: -line.amountFen)
            try command.post(db)
        case .match, .ignore: throw ImportError.invalidChoice
        }
    }
}
