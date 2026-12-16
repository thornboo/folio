import Foundation
import GRDB

extension LedgerStore {
    func undoImport(_ batchID: String, requestID: UUID = UUID()) async throws {
        let undo = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            if try undo.alreadyApplied(db) {
                let batch = try String.fetchOne(
                    db, sql: "SELECT id FROM import_batches WHERE undone_by=?", arguments: [undo.id])
                guard batch == batchID else { throw LedgerError.mismatchedRetry }
                return
            }
            guard
                let operation = try String.fetchOne(
                    db,
                    sql: """
                        SELECT operation_id FROM import_batches WHERE id=? AND payload_hash IS NOT NULL AND undone_by IS NULL
                        """, arguments: [batchID])
            else { throw ImportError.stale }
            try undo.start(db, action: "undo", undoOf: operation)
            let entries = try Row.fetchAll(
                db,
                sql: """
                    SELECT o.transaction_id, EXISTS(
                        SELECT 1 FROM source_links active WHERE active.event_id=o.event_id
                            AND active.transaction_id=o.transaction_id AND active.import_id=o.import_id
                            AND active.unlinked_by IS NULL
                    ) AS still_linked
                    FROM source_links o WHERE o.import_id=? AND o.created_entry=1
                        AND NOT EXISTS (SELECT 1 FROM transactions r WHERE r.related_id=o.transaction_id
                            AND r.kind='reversal' AND r.status='posted')
                    ORDER BY o.rowid DESC
                    """, arguments: [batchID])
            try db.execute(
                sql: "UPDATE source_links SET unlinked_by=? WHERE import_id=? AND unlinked_by IS NULL",
                arguments: [undo.id, batchID])
            try db.execute(sql: "UPDATE source_events SET state='ignored' WHERE import_id=?", arguments: [batchID])
            var retained = Set<String>()
            try ImportPostings.validate(db) { postings in
                for row in entries {
                    let id: String = row["transaction_id"]
                    let linked: Bool = row["still_linked"]
                    if try !linked || ImportQueries.shouldRetain(db, entryID: id) {
                        retained.insert(id)
                        continue
                    }
                    let reverse = try LedgerCommand(UUID(), date: Date())
                    try Self.reverseEntry(db, command: reverse, transactionID: id, batch: postings)
                }
            }
            try db.execute(
                sql: "UPDATE import_batches SET undone_by=?, retained_count=? WHERE id=? AND undone_by IS NULL",
                arguments: [undo.id, retained.count, batchID])
            guard db.changesCount == 1 else { throw ImportError.stale }
        }
    }
}

extension ImportQueries {
    /// Keep entries other sources still support, or that the user has since reconciled.
    fileprivate static func shouldRetain(_ db: Database, entryID: String) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS (
                    SELECT 1 FROM source_links WHERE transaction_id=? AND unlinked_by IS NULL
                    UNION ALL SELECT 1 FROM cash_commitments WHERE settled_by=?
                    UNION ALL SELECT 1 FROM goal_purchases WHERE transaction_id=? AND unlinked_by IS NULL
                    UNION ALL SELECT 1 FROM savings_events WHERE transaction_id=? AND unlinked_by IS NULL
                    UNION ALL SELECT 1 FROM installments WHERE id=? AND statement_id IS NOT NULL
                    UNION ALL SELECT 1 FROM transactions t WHERE t.related_id=? AND t.status='posted'
                        AND NOT EXISTS (SELECT 1 FROM transactions r WHERE r.related_id=t.id AND r.status='posted' AND r.kind='reversal')
                    UNION ALL SELECT 1 FROM posting_details d JOIN postings p ON p.id=d.posting_id
                        WHERE p.transaction_id=? AND d.operation_id<>p.transaction_id
                    UNION ALL SELECT 1 FROM v_reserves WHERE plan_id=? AND reserved_minor<>0
                )
                """, arguments: [entryID, entryID, entryID, entryID, entryID, entryID, entryID, entryID]) == true
    }
}

extension LedgerCommand {
    /// Individually reversing a purchase reopens all supporting observations, not just one file.
    func reopenSources(_ db: Database, transactionID: String) throws {
        try db.execute(
            sql: "UPDATE source_links SET unlinked_by=? WHERE transaction_id=? AND unlinked_by IS NULL",
            arguments: [id, transactionID])
        if db.changesCount == 0 { return }
        try db.execute(
            sql: """
                UPDATE source_events SET state='pending',review_reason=?
                WHERE id IN (SELECT event_id FROM source_links WHERE unlinked_by=? AND transaction_id=?)
                """, arguments: [ImportReason.reversed.rawValue, id, transactionID])
    }
}
