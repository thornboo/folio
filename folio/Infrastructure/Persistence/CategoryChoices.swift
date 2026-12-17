import Foundation
import GRDB

extension CategoryChoice {
    /// A preview override, an actual category edit, or an explicit category
    /// picker choice with its receipt. A bulk "select suggestions" is none of these.
    /// The operation order belongs to this binding. Unlike the purchase date it
    /// also advances for a correction or the late import of an older purchase.
    static func current(in db: Database, now: Int64) throws -> History {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT t.id, d.posting_id, d.operation_id, d.category_id, o.rowid AS ordinal
                FROM transactions t
                JOIN postings p ON p.transaction_id=t.id AND p.amount_minor>0
                JOIN posting_details d ON d.posting_id=p.id AND d.manually_locked=1
                JOIN categories c ON c.id=d.category_id AND c.kind='expense' AND c.archived_at IS NULL
                JOIN operations o ON o.id=d.operation_id AND o.actor='user' AND o.grant_id IS NULL
                JOIN source_links l ON l.transaction_id=t.id AND l.created_entry=1 AND l.unlinked_by IS NULL
                JOIN source_events s ON s.id=l.event_id AND s.import_id=l.import_id AND s.state='accepted'
                LEFT JOIN agent_receipts r ON r.request_id=o.id
                WHERE t.kind='expense' AND t.status='posted' AND t.occurred_at BETWEEN ? AND ?
                  AND NOT EXISTS (SELECT 1 FROM operations u WHERE u.undo_of=o.id)
                  AND (
                    (o.id=t.id AND o.action='record' AND c.parent_id IS NULL AND EXISTS (
                        SELECT 1 FROM change_log h WHERE h.operation_id=o.id AND h.entity='source_events'
                        AND h.entity_id=s.id AND h.field='chosen_category' AND h.new_value=c.name))
                    OR (o.id<>t.id AND o.action='classify' AND (
                        r.request_id IS NULL OR (
                            r.kind='classify' AND r.transaction_id=t.id AND r.posting_id=p.id AND r.category_id=c.id
                            AND EXISTS (SELECT 1 FROM change_log h WHERE h.operation_id=o.id
                                AND h.entity='agent_receipts' AND h.entity_id=o.id
                                AND h.field='chosen_category_id' AND h.new_value=c.id))))
                  )
                """,
            arguments: [now - RuleSuggestion.window, now])
        let selections = rows.reduce(into: [Self: Int64]()) { result, row in
            let choice = Self(
                transactionID: row["id"], postingID: row["posting_id"], operationID: row["operation_id"],
                categoryID: row["category_id"])
            result[choice] = row["ordinal"]
        }
        // Read in the same transaction. Exclude every pre-existing operation
        // from a later reminder, including choices currently hidden by a refund.
        let latest = try Int64.fetchOne(db, sql: "SELECT max(rowid) FROM operations") ?? 0
        return History(selections: selections, recordedThrough: latest)
    }
}
