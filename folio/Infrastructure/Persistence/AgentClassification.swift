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

    static func undo(_ db: Database, command: LedgerCommand, entry: LedgerEntry, originalID: String) throws {
        let current = try checked(db, entry: entry)
        guard current.locked, current.operationID == originalID, !current.archived else { throw AgentFailure.stale }

        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT field, old_value, new_value FROM change_log l
                JOIN operations o ON o.id=l.operation_id
                WHERE l.operation_id=? AND l.entity='posting_details' AND l.entity_id=?
                  AND o.actor='user' AND o.action='classify'
                  AND NOT EXISTS (SELECT 1 FROM operations WHERE undo_of=o.id)
                """, arguments: [originalID, current.postingID])
        let expected = current.loggedFields
        var old = [String: String?]()
        for row in rows {
            let field: String = row["field"]
            guard let value = expected[field], value == (row["new_value"] as String?) else {
                throw AgentFailure.stale
            }
            old.updateValue(row["old_value"], forKey: field)
        }
        let prior = LedgerClassification(
            postingID: current.postingID, categoryID: old["category_id"] ?? nil,
            operationID: old["operation_id"] ?? nil, projectID: current.projectID,
            locked: false, exists: old["existed"] == "1")
        guard old == prior.loggedFields, prior.exists == (prior.operationID != nil),
            prior.exists || (prior.categoryID == nil && prior.projectID == nil)
        else { throw AgentFailure.stale }
        if let id = prior.categoryID, try !ManualJournal.expenseCategories(db).contains(where: { $0.id == id }) {
            throw AgentFailure.stale
        }

        try command.start(db, action: "undo", undoOf: originalID)
        try replace(db, command: command, from: current, to: prior)
    }

    private static func checked(_ db: Database, entry: LedgerEntry) throws -> LedgerClassification {
        guard entry.kind == .expense, !entry.isReversed, let detail = entry.classification,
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
