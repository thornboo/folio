import Foundation
import GRDB

enum AgentReceipts {
    /// Look up the exact original link, even after the same observation was
    /// detached, imported again or manually linked to the same expense.
    static func history(_ db: Database) throws -> [AgentReceipt] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                WITH receipts AS (
                    SELECT request_id,group_id,kind,transaction_id,source_id,refund_id,posting_id,category_id,
                           amount_minor,source_snapshot,NULL AS grant_id,NULL AS cycle_start
                    FROM agent_receipts
                    UNION ALL
                    -- Each automatic classification is independently reversible.
                    SELECT request_id,request_id,'classify',transaction_id,source_id,NULL,posting_id,category_id,
                           amount_minor,source_snapshot,grant_id,cycle_start
                    FROM agent_rule_receipts
                )
                SELECT r.*, o.created_at, l.id AS link_id, old.old_value AS previous_id,
                       v.rule_id, v.merchant, v.revision,
                       coalesce(p.name || ' / ', '') || c.name AS category,
                       coalesce(pp.name || ' / ', '') || prior.name AS previous,
                       CASE r.kind
                           WHEN 'classify' THEN EXISTS(SELECT 1 FROM operations WHERE undo_of=r.request_id)
                           WHEN 'link' THEN l.unlinked_by IS NOT NULL
                           WHEN 'refund' THEN EXISTS(SELECT 1 FROM transactions x WHERE x.related_id=r.refund_id
                                                   AND x.kind='reversal' AND x.status='posted')
                       END AS undone
                FROM receipts r JOIN operations o ON o.id=r.request_id
                LEFT JOIN agent_rule_versions v ON v.grant_id=r.grant_id
                LEFT JOIN source_links l ON l.event_id=r.source_id
                    AND l.operation_id=coalesce(r.refund_id, r.request_id)
                    AND l.transaction_id=coalesce(r.refund_id, r.transaction_id)
                LEFT JOIN change_log old ON old.operation_id=r.request_id AND old.entity='posting_details'
                    AND old.entity_id=r.posting_id AND old.field='category_id'
                LEFT JOIN categories c ON c.id=r.category_id LEFT JOIN categories p ON p.id=c.parent_id
                LEFT JOIN categories prior ON prior.id=old.old_value LEFT JOIN categories pp ON pp.id=prior.parent_id
                ORDER BY o.created_at DESC, o.rowid DESC
                """)
        var seen = Set<String>()
        return try rows.map { row in
            let request: String = try row.decode(forColumn: "request_id")
            guard seen.insert(request).inserted,
                let kind = try AgentEffect(rawValue: row.decode(forColumn: "kind"))
            else { throw LedgerError.inconsistentData }
            let seconds: Int64 = try row.decode(forColumn: "created_at")
            let grantID: String? = try row.decode(forColumn: "grant_id")
            let rule = try grantID.map { grant in
                try AgentReceipt.Rule(
                    grantID: grant, ruleID: row.decode(forColumn: "rule_id"),
                    merchant: row.decode(forColumn: "merchant"), revision: row.decode(forColumn: "revision"),
                    cycleStart: row.decode(forColumn: "cycle_start"))
            }
            return try AgentReceipt(
                id: request, groupID: row.decode(forColumn: "group_id"), kind: kind,
                transactionID: row.decode(forColumn: "transaction_id"), eventID: row.decode(forColumn: "source_id"),
                linkID: row.decode(forColumn: "link_id"), refundID: row.decode(forColumn: "refund_id"),
                postingID: row.decode(forColumn: "posting_id"), categoryID: row.decode(forColumn: "category_id"),
                oldCategoryID: row.decode(forColumn: "previous_id"), categoryPath: row.decode(forColumn: "category"),
                priorPath: row.decode(forColumn: "previous"), amountFen: row.decode(forColumn: "amount_minor"),
                created: Date(timeIntervalSince1970: TimeInterval(seconds)),
                sourceSnapshot: row.decode(forColumn: "source_snapshot"), undone: row.decode(forColumn: "undone"),
                rule: rule)
        }
    }

    /// A missing request in an otherwise committed group is a conflict, never
    /// permission to run the missing subset. Undo uses the native operation log.
    static func recorded(_ db: Database, group: AgentStepGroup) throws -> Bool {
        guard (1...20).contains(group.requests.count), Set(group.requests).count == group.requests.count,
            group.digest.count == 32
        else { throw AgentFailure.invalidCheckpoint }
        let id = group.id.uuidString
        let count = try Int.fetchOne(
            db,
            sql: """
                SELECT (SELECT count(*) FROM agent_receipts WHERE group_id=?) +
                       (SELECT count(*) FROM change_log WHERE entity='agent_undo' AND entity_id=?)
                """, arguments: [id, id])
        if count == 0 {
            for request in group.requests {
                guard
                    try String.fetchOne(
                        db, sql: "SELECT id FROM operations WHERE id=?",
                        arguments: [request.uuidString]) == nil
                else { throw LedgerError.mismatchedRetry }
            }
            return false
        }
        guard count == group.requests.count else { throw LedgerError.mismatchedRetry }
        for (index, request) in group.requests.enumerated() {
            let match: String?
            if group.isUndo {
                match = try String.fetchOne(
                    db,
                    sql: """
                        SELECT operation_id FROM change_log
                        WHERE entity='agent_undo' AND entity_id=? AND operation_id=? AND field=? AND new_value=?
                        """,
                    arguments: [id, request.uuidString, group.taskID.uuidString, group.digest.base64EncodedString()])
            } else {
                match = try String.fetchOne(
                    db,
                    sql: """
                        SELECT request_id FROM agent_receipts
                        WHERE group_id=? AND request_id=? AND task_id=? AND digest=? AND item_index=? AND item_count=?
                        """, arguments: [id, request.uuidString, group.taskID.uuidString, group.digest, index, count])
            }
            guard match != nil else { throw LedgerError.mismatchedRetry }
        }
        return true
    }
}

extension LedgerStore {
    func actionBook(for snapshot: LedgerSnapshot, binding: UUID, recovered: Int = 0) async throws -> AgentActionBook {
        let history = try await queue.read { try AgentReceipts.history($0) }
        return AgentActionBook(snapshot: snapshot, binding: binding, history: history, recovered: recovered)
    }

    /// Reconcile, never execute. If no receipt exists the user must make a fresh selection.
    func reconcileAgentSteps(_ device: AgentTaskStore) async throws -> Int {
        let groups = try await device.pendingSteps()
        var completed = 0
        for group in groups {
            try Task.checkCancellation()
            if try await queue.read({ try AgentReceipts.recorded($0, group: group) }) { completed += 1 }
            try await device.finish(group)
        }
        return completed
    }
}
