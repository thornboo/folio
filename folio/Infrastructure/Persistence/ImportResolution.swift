import Foundation
import GRDB

extension LedgerStore {
    func resolveImport(_ event: ImportEvidence, as resolution: ImportResolution, requestID: UUID = UUID()) async throws
    {
        let decision = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            _ = try Self.resolveImport(db, event: event, as: resolution, decision: decision)
        }
    }

    /// Runs inside the caller's transaction so a confirmed action and its receipt commit together.
    /// Returns the linked transaction for a new decision, nil for an ignore or a verified replay.
    static func resolveImport(
        _ db: Database, event: ImportEvidence, as resolution: ImportResolution, decision: LedgerCommand
    ) throws -> String? {
        let digest = StatementValues.digest([event.batchID, event.id] + resolution.fields)
        if try decision.alreadyApplied(db) {
            let prior = try String.fetchOne(
                db,
                sql: """
                    SELECT new_value FROM change_log WHERE operation_id=? AND entity='source_events' AND field='decision'
                    """, arguments: [decision.id])
            guard prior == digest else { throw LedgerError.mismatchedRetry }
            return nil
        }
        guard let item = try ImportQueries.evidence(db, id: event.id).first,
            item.batchID == event.batchID, item.isPending, item.reason == event.reason
        else { throw ImportError.stale }
        try decision.start(db, action: "match")
        try decision.log(db, entity: "source_events", key: item.id, field: "decision", new: digest)
        if resolution == .ignore {
            try db.execute(sql: "UPDATE source_events SET state='ignored' WHERE id=?", arguments: [item.id])
            return nil
        }
        guard item.acceptedVersionFen == nil else { throw ImportError.conflict }
        let transaction: String
        let owner: LedgerCommand
        if case .match(let id, let fundID) = resolution {
            guard let entry = try ManualJournal.entries(db, id: id).first,
                try item.canMatch(entry, supportedBy: ImportQueries.evidence(db, transaction: id))
            else { throw ImportError.invalidChoice }
            if let fundID {
                let command = try LedgerCommand(UUID(), date: Date())
                let fund = try FundQueries.open(db, id: fundID, on: command.day)
                try command.attachFund(db, item: fund, entry: entry, amount: item.line.amountFen)
            }
            transaction = id
            owner = decision
        } else {
            guard !item.hasActiveEntry, item.noticeTargetID == nil else { throw ImportError.invalidChoice }
            owner = try LedgerCommand(UUID(), date: item.line.date)
            try Self.postResolution(db, command: owner, item: item, as: resolution)
            transaction = owner.id
        }
        try db.execute(
            sql: "UPDATE source_events SET state='accepted' WHERE id=? AND state='pending'", arguments: [item.id])
        guard db.changesCount == 1 else { throw ImportError.stale }
        try owner.linkSource(
            db, eventID: item.id, transactionID: transaction, batch: item.batchID, created: owner.id != decision.id)
        return transaction
    }

    /// Unlink just this observation. The journal and other supporting sources stay intact.
    func unlinkImport(_ event: ImportEvidence, requestID: UUID = UUID()) async throws {
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            try Self.unlinkImport(db, event: event, command: command)
        }
    }

    static func unlinkImport(_ db: Database, event: ImportEvidence, command: LedgerCommand) throws {
        guard let link = event.linkID, let transaction = event.transactionID else { throw ImportError.stale }
        if try command.alreadyApplied(db) {
            guard
                try String.fetchOne(db, sql: "SELECT unlinked_by FROM source_links WHERE id=?", arguments: [link])
                    == command.id
            else { throw LedgerError.mismatchedRetry }
            return
        }
        try command.start(db, action: "match")
        try db.execute(
            sql: """
                UPDATE source_links SET unlinked_by=?
                WHERE id=? AND event_id=? AND import_id=? AND transaction_id=? AND unlinked_by IS NULL
                """, arguments: [command.id, link, event.id, event.batchID, transaction])
        guard db.changesCount == 1 else { throw ImportError.stale }
        try db.execute(
            sql: "UPDATE source_events SET state='pending', review_reason=? WHERE id=?",
            arguments: [ImportReason.reversed.rawValue, event.id])
    }

    private static func postResolution(
        _ db: Database, command: LedgerCommand, item: ImportEvidence, as resolution: ImportResolution
    ) throws {
        let line = item.line
        switch resolution {
        case .record(let kind, let account, let category, let bill, let historical, let fundID):
            guard item.canRecord,
                (kind == .expense && line.direction != .incoming) || (kind == .income && line.direction != .outgoing)
            else { throw ImportError.invalidChoice }
            let input = EntryDraft(
                kind: kind, amountFen: line.amountFen, accountID: account, channel: item.source.name,
                memo: line.merchant, category: cleaned(category))
            if let fundID {
                let fund = try FundQueries.open(db, id: fundID, on: command.day)
                guard !historical, fund.kind != .refund, fund.accountID == account, fund.kind.entryKind == kind,
                    fund.accepts(line.amountFen), bill == nil || fund.billID == nil
                else { throw FundError.invalidSettlement }
                try FundQueries.release(db, item: fund, at: command.seconds)
                try postEntry(db, command: command, input: input, settling: bill)
                if fund.kind == .deposit {
                    let movement = try LedgerCommand(UUID(), date: line.date)
                    try movement.start(db, action: "reconcile")
                    try movement.moveDeposit(db, account: fund.accountID, cashDelta: fund.amountFen)
                    try FundQueries.append(
                        db, item: fund, command: movement, action: .settled, amount: line.amountFen,
                        transaction: command.id)
                } else {
                    try FundQueries.append(
                        db, item: fund, command: command, action: .settled, amount: line.amountFen,
                        transaction: command.id)
                }
            } else {
                try postEntry(db, command: command, input: input, settling: bill, historical: historical)
            }
        case .transfer(let from, let to):
            guard item.canRecord else { throw ImportError.invalidChoice }
            try postEntry(
                db, command: command,
                input: EntryDraft(
                    kind: .transfer, amountFen: line.amountFen, accountID: from,
                    destinationID: to, channel: item.source.name, memo: line.merchant))
        case .repay(let from, let statement):
            guard !item.isFinancingEvidence, line.kind != .refund,
                line.direction != .incoming || line.kind == .repayment
            else {
                throw ImportError.invalidChoice
            }
            try postRepayment(
                db, command: command, statementID: statement, from: from, amountFen: line.amountFen,
                dateOnly: line.dateOnly)
        case .refund(let expense):
            guard let original = try ManualJournal.entries(db, id: expense).first, item.canRefund(original) else {
                throw ImportError.invalidChoice
            }
            try postRefund(db, command: command, original: original, amountFen: line.amountFen, evidence: item)
        case .match, .ignore: throw ImportError.invalidChoice
        }
    }
}
