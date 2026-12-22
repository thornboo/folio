import Foundation
import GRDB

/// Runs inside the confirmation transaction. Only the expense-side annotation
/// changes. A receipt failure rolls these fields and the operation back together.
enum AgentClassification {
    static func apply(_ db: Database, command: LedgerCommand, entry: LedgerEntry, category: LedgerCategory) throws {
        let prior = try checked(db, entry: entry)
        guard !prior.locked, !prior.archived, prior.categoryID != category.id,
            try ManualJournal.expenseCategories(db).contains(category)
        else { throw AgentFailure.stale }

        let next = LedgerClassification(
            postingID: prior.postingID, categoryID: category.id, operationID: command.id,
            projectID: prior.projectID, locked: true, exists: true)
        try command.start(db, action: "classify")
        try replace(db, command: command, from: prior, to: next)
    }

    /// Called only by the local rule executor. A separate immutable receipt must
    /// pass the scope and quota checks before the enclosing transaction commits.
    static func applyRule(
        _ db: Database, command: LedgerCommand, entry: LedgerEntry, category: LedgerCategory, grantID: String
    ) throws {
        let prior = try checked(db, entry: entry)
        guard !entry.historical, !prior.locked, !prior.archived, prior.categoryID == nil,
            prior.exists == (prior.operationID != nil)
        else { throw AgentFailure.stale }

        // Only the owning import can supply the account, merchant and scope.
        // Look up the exact category ID rather than scanning the category list per item.
        try db.execute(
            sql: """
                INSERT INTO operations(id,actor,action,created_at,grant_id)
                SELECT ?, 'agent', 'classify', ?, v.grant_id
                FROM agent_rule_versions v JOIN grants g ON g.id=v.grant_id
                JOIN categories c ON c.id=v.category_id LEFT JOIN categories p ON p.id=c.parent_id
                JOIN source_links l ON l.transaction_id=? AND l.created_entry=1 AND l.unlinked_by IS NULL
                JOIN source_events s ON s.id=l.event_id AND s.import_id=l.import_id AND s.state='accepted'
                WHERE v.grant_id=? AND g.action='classify' AND g.revoked_at IS NULL
                  AND g.account_id=v.account_id AND s.account_id=v.account_id AND v.account_id=?
                  AND s.provider=v.provider AND s.source_scope=v.scope AND s.merchant_hint=v.merchant
                  AND s.identified_merchant=1
                  AND s.date_only=0 AND s.occurred_at>g.granted_at AND s.occurred_at<=? AND v.expires_at>?
                  AND s.amount_minor=? AND s.amount_minor<=g.max_per_action_minor
                  AND c.id=? AND c.kind='expense' AND c.archived_at IS NULL
                  AND (c.parent_id IS NULL OR (p.kind='expense' AND p.parent_id IS NULL AND p.archived_at IS NULL))
                  AND coalesce(p.name || ' / ', '') || c.name=?
                  AND NOT EXISTS (SELECT 1 FROM agent_rule_receipts WHERE source_id=s.id OR posting_id=?)
                """,
            arguments: [
                command.id, command.seconds, entry.id, grantID, entry.draft.accountID,
                command.seconds, command.seconds, entry.amountFen, category.id, category.path, prior.postingID,
            ])
        guard db.changesCount == 1 else { throw AgentFailure.stale }
        let next = LedgerClassification(
            postingID: prior.postingID, categoryID: category.id, operationID: command.id,
            projectID: prior.projectID, locked: false, exists: true)
        try replace(db, command: command, from: prior, to: next)
    }

    static func undo(
        _ db: Database, command: LedgerCommand, entry: LedgerEntry, originalID: String, grantID: String? = nil
    ) throws {
        let current = try checked(db, entry: entry)
        guard current.locked == (grantID == nil), current.operationID == originalID, !current.archived,
            grantID == nil || current.agentAssigned
        else {
            throw AgentFailure.stale
        }

        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT field, old_value, new_value FROM change_log l
                JOIN operations o ON o.id=l.operation_id
                WHERE l.operation_id=? AND l.entity='posting_details' AND l.entity_id=?
                  AND o.actor=? AND o.grant_id IS ? AND o.action='classify'
                  AND NOT EXISTS (SELECT 1 FROM operations WHERE undo_of=o.id)
                """, arguments: [originalID, current.postingID, grantID == nil ? "user" : "agent", grantID])
        let expected = current.loggedFields
        var old = [String: String?]()
        for row in rows {
            let field: String = row["field"]
            guard let value = expected[field],
                (field == "project_id" ? row["old_value"] as String? : value) == (row["new_value"] as String?)
            else {
                throw AgentFailure.stale
            }
            old.updateValue(row["old_value"], forKey: field)
        }
        let prior = LedgerClassification(
            postingID: current.postingID, categoryID: old["category_id"] ?? nil,
            operationID: old["operation_id"] ?? nil, projectID: old["project_id"] ?? nil,
            locked: false, exists: old["existed"] == "1")
        guard old == prior.loggedFields, prior.exists == (prior.operationID != nil),
            grantID == nil || prior.categoryID == nil,
            prior.exists || (prior.categoryID == nil && prior.projectID == nil)
        else { throw AgentFailure.stale }
        if let id = prior.categoryID, try !ManualJournal.expenseCategories(db).contains(where: { $0.id == id }) {
            throw AgentFailure.stale
        }

        // Undo owns the classification only. Preserve a later, independently logged user project edit.
        let restored = try prior.preservingProject(db, current: current, after: originalID)
        try command.start(db, action: "undo", undoOf: originalID)
        try replace(db, command: command, from: current, to: restored)
    }

    private static func checked(_ db: Database, entry: LedgerEntry) throws -> LedgerClassification {
        guard entry.kind == .expense, !entry.isReversed, entry.splitID == nil, let detail = entry.classification,
            let current = try ManualJournal.entries(db, id: entry.id).first,
            current.kind == .expense, !current.isReversed, current.classification == detail,
            current.category == entry.category,
            try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS(SELECT 1 FROM postings p JOIN accounts a ON a.id=p.account_id
                        WHERE p.id=? AND p.transaction_id=? AND a.kind='expense' AND p.amount_minor=?)
                    """, arguments: [detail.postingID, entry.id, entry.amountFen]) == true
        else { throw AgentFailure.stale }
        return detail
    }

    private static func replace(
        _ db: Database, command: LedgerCommand, from old: LedgerClassification, to new: LedgerClassification
    ) throws {
        if new.exists {
            try db.execute(
                sql: """
                    INSERT INTO posting_details(posting_id,category_id,project_id,manually_locked,operation_id)
                    VALUES (?,?,?,?,?) ON CONFLICT(posting_id) DO UPDATE SET
                        category_id=excluded.category_id, manually_locked=excluded.manually_locked,
                        operation_id=excluded.operation_id
                    """, arguments: [new.postingID, new.categoryID, new.projectID, new.locked, new.operationID])
        } else {
            try db.execute(sql: "DELETE FROM posting_details WHERE posting_id=?", arguments: [old.postingID])
        }
        guard db.changesCount == 1 else { throw AgentFailure.stale }
        let previous = old.loggedFields
        for (field, value) in new.loggedFields {
            try command.log(
                db, entity: "posting_details", key: new.postingID, field: field,
                old: previous[field] ?? nil, new: value)
        }
    }
}

extension LedgerClassification {
    fileprivate var loggedFields: [String: String?] {
        [
            "existed": exists ? "1" : "0",
            "category_id": categoryID,
            "operation_id": operationID,
            "project_id": projectID,
            "manually_locked": exists ? (locked ? "1" : "0") : nil,
        ]
    }
}
