import Foundation
import GRDB

extension LedgerStore {
    func retainedImportEntries(_ batchID: String) async throws -> Set<String> {
        try await queue.read { db in try ImportUndoPlan(db, batchID: batchID).retained }
    }

    func undoImport(_ batchID: String, requestID: UUID = UUID(), expectedRetained: Set<String>? = nil) async throws {
        let undo = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            if try undo.alreadyApplied(db) {
                let batch = try String.fetchOne(
                    db, sql: "SELECT id FROM import_batches WHERE undone_by=?", arguments: [undo.id])
                guard batch == batchID else { throw LedgerError.mismatchedRetry }
                return
            }
            let plan = try ImportUndoPlan(db, batchID: batchID)
            if let expectedRetained, plan.retained != expectedRetained { throw ImportError.stale }
            try undo.start(db, action: "undo", undoOf: plan.operation)
            // Only the automatic annotation proven to belong to this import can
            // be unwound. Check its proof while the original link is intact.
            for id in plan.reversals {
                guard let rule = plan.imageRules[id] else { continue }
                try Self.verifyAgentReceipt(db, requestID: rule.requestID, automatic: true)
                guard let entry = try ManualJournal.entries(db, id: id).first else { throw ImportError.stale }
                try AgentClassification.undo(
                    db, command: LedgerCommand(UUID(), date: Date()), entry: entry,
                    originalID: rule.requestID, grantID: rule.grantID)
            }
            try db.execute(
                sql: "UPDATE source_links SET unlinked_by=? WHERE import_id=? AND unlinked_by IS NULL",
                arguments: [undo.id, batchID])
            try db.execute(sql: "UPDATE source_events SET state='ignored' WHERE import_id=?", arguments: [batchID])
            try ImportPostings.validate(db) { postings in
                for id in plan.reversals {
                    let reverse = try LedgerCommand(UUID(), date: Date())
                    try Self.reverseEntry(db, command: reverse, transactionID: id, batch: postings)
                }
            }
            try db.execute(
                sql: "UPDATE import_batches SET undone_by=?, retained_count=? WHERE id=? AND undone_by IS NULL",
                arguments: [undo.id, plan.retained.count, batchID])
            guard db.changesCount == 1 else { throw ImportError.stale }
        }
    }
}

/// Project the same removals for a read-only preview and again inside the undo transaction.
private struct ImportUndoPlan {
    let operation: String
    let retained: Set<String>
    let reversals: [String]
    let imageRules: [String: (requestID: String, grantID: String)]

    init(_ db: Database, batchID: String) throws {
        guard
            let operation = try String.fetchOne(
                db,
                sql: """
                    SELECT operation_id FROM import_batches WHERE id=? AND undone_by IS NULL
                        AND (payload_hash IS NOT NULL OR EXISTS (SELECT 1 FROM legacy_batches WHERE id=import_batches.id))
                    """, arguments: [batchID])
        else { throw ImportError.stale }
        self.operation = operation
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT o.transaction_id, t.id AS dependent_id, owned.operation_id AS image_rule, rule.grant_id,
                    NOT EXISTS (
                        SELECT 1 FROM source_links active WHERE active.event_id=o.event_id
                            AND active.transaction_id=o.transaction_id AND active.import_id=o.import_id
                            AND active.unlinked_by IS NULL
                    ) OR EXISTS (
                        SELECT 1 FROM source_links s WHERE s.transaction_id=o.transaction_id
                            AND s.unlinked_by IS NULL AND s.import_id IS NOT o.import_id
                        UNION ALL SELECT 1 FROM cash_commitments WHERE settled_by=o.transaction_id
                        UNION ALL SELECT 1 FROM income_occurrences WHERE transaction_id=o.transaction_id AND reopened_by IS NULL
                        UNION ALL SELECT 1 FROM v_fund_progress WHERE expense_id=o.transaction_id
                            AND (is_open=1 OR settled_minor>0)
                        UNION ALL SELECT 1 FROM goal_purchases WHERE transaction_id=o.transaction_id AND unlinked_by IS NULL
                        UNION ALL SELECT 1 FROM savings_events WHERE transaction_id=o.transaction_id AND unlinked_by IS NULL
                        UNION ALL SELECT 1 FROM installments WHERE id=o.transaction_id AND statement_id IS NOT NULL
                        UNION ALL SELECT 1 FROM v_financed_sources WHERE source_id=o.transaction_id
                        UNION ALL SELECT 1 FROM expense_splits WHERE expense_id=o.transaction_id AND retired_by IS NULL
                        UNION ALL SELECT 1 FROM v_expense_groups WHERE expense_id=o.transaction_id
                        UNION ALL SELECT 1 FROM v_expense_recoveries WHERE transaction_id=o.transaction_id
                        UNION ALL SELECT 1 FROM batch_correction_items i WHERE i.entry_id=o.transaction_id
                            AND NOT EXISTS (SELECT 1 FROM operations u WHERE u.undo_of=i.batch_id)
                        UNION ALL SELECT 1 FROM posting_details d JOIN postings p ON p.id=d.posting_id
                            WHERE p.transaction_id=o.transaction_id AND (
                                (d.project_id IS NOT NULL AND NOT EXISTS (
                                    SELECT 1 FROM legacy_batches WHERE id=o.import_id AND d.operation_id=p.transaction_id
                                )) OR (
                                d.operation_id<>p.transaction_id
                                AND (d.operation_id IS NOT owned.operation_id OR d.posting_id IS NOT owned.posting_id)))
                        UNION ALL SELECT 1 FROM v_reserves WHERE plan_id=o.transaction_id AND reserved_minor<>0
                    ) AS protected
                FROM source_links o
                LEFT JOIN agent_rule_receipts rule ON rule.source_id=o.event_id
                    AND rule.transaction_id=o.transaction_id AND EXISTS (
                        SELECT 1 FROM change_log h WHERE h.operation_id=? AND h.entity='source_events'
                            AND h.entity_id=o.event_id AND h.field IN ('receipt_digest','standing_expense','reconciled_category')
                            AND length(h.new_value)=64
                    )
                LEFT JOIN posting_details owned ON owned.posting_id=rule.posting_id
                    AND owned.operation_id=rule.request_id AND owned.category_id=rule.category_id
                    AND owned.manually_locked=0 AND EXISTS (
                        SELECT 1 FROM categories c LEFT JOIN categories parent ON parent.id=c.parent_id
                        WHERE c.id=owned.category_id AND c.archived_at IS NULL AND parent.archived_at IS NULL
                    )
                LEFT JOIN transactions t ON t.related_id=o.transaction_id AND t.status='posted'
                    AND NOT EXISTS (SELECT 1 FROM transactions r WHERE r.related_id=t.id
                        AND r.kind='reversal' AND r.status='posted')
                WHERE o.import_id=? AND o.created_entry=1
                    AND NOT EXISTS (SELECT 1 FROM transactions r WHERE r.related_id=o.transaction_id
                        AND r.kind='reversal' AND r.status='posted')
                ORDER BY o.rowid DESC
                """, arguments: [operation, batchID])
        // One owner may have several refund rows. A refund releases its original
        // purchase only if it will itself be reversed earlier in this batch.
        var seen = Set<String>()
        var retained = Set<String>()
        var ordered: [String] = []
        var linkedRules = [String: (String, String)]()
        for row in rows {
            let id: String = row["transaction_id"]
            if seen.insert(id).inserted { ordered.append(id) }
            if let request: String = row["image_rule"], let grant: String = row["grant_id"] {
                linkedRules[id] = (request, grant)
            }
            if row["protected"] as Bool { retained.insert(id) }
            if let child: String = row["dependent_id"], !seen.contains(child) || retained.contains(child) {
                retained.insert(id)
            }
        }
        imageRules = linkedRules
        self.retained = retained
        reversals = ordered.filter { !retained.contains($0) }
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
                UPDATE source_events SET state=CASE WHEN id IN (SELECT event_id FROM legacy_rows)
                    THEN 'ignored' ELSE 'pending' END,review_reason=?
                WHERE id IN (SELECT event_id FROM source_links WHERE unlinked_by=? AND transaction_id=?)
                """, arguments: [ImportReason.reversed.rawValue, id, transactionID])
    }
}
