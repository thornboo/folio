import Foundation
import GRDB

enum ExpenseQueries {
    /// Fetch child rows separately. Joining three payees to the journal must
    /// never create three copies of the original debit.
    static func hydrate(_ db: Database, entries: inout [LedgerEntry], id: String?, day: String?) throws {
        guard entries.contains(where: { $0.splitID != nil }) else { return }
        let arguments: StatementArguments = [id, id, day, day]
        var recoveries: [String: [ExpenseRecovery]] = [:]
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT r.*,t.business_day,a.name AS account_name
                FROM v_expense_recoveries r JOIN transactions t ON t.id=r.transaction_id
                JOIN postings l ON l.transaction_id=t.id AND l.amount_minor>0
                JOIN accounts a ON a.id=l.account_id JOIN transactions e ON e.id=r.expense_id
                WHERE (? IS NULL OR e.id=?) AND (? IS NULL OR e.business_day=?)
                ORDER BY t.occurred_at DESC,r.id
                """, arguments: arguments)
        {
            recoveries[row["part_id"], default: []].append(
                .init(
                    id: row["id"], entryID: row["transaction_id"], amountFen: row["amount_minor"],
                    day: row["business_day"], accountName: row["account_name"], created: row["created_entry"]))
        }
        // Older backups have no per-refund rows until their next migration.
        var offsets: [String: Int64]?
        if entries.contains(where: { $0.splitID != nil && $0.refundedFen > 0 }),
            try db.tableExists("expense_refund_parts")
        {
            offsets = [:]
            for row in try Row.fetchAll(
                db,
                sql: """
                    SELECT a.part_id,sum(a.amount_minor) AS total FROM expense_refund_parts a
                    JOIN expense_parts p ON p.id=a.part_id JOIN expense_splits s ON s.id=p.split_id
                    JOIN transactions e ON e.id=s.expense_id JOIN transactions r ON r.id=a.refund_id
                    WHERE s.retired_by IS NULL AND r.status='posted'
                      AND (? IS NULL OR e.id=?) AND (? IS NULL OR e.business_day=?)
                      AND NOT EXISTS (SELECT 1 FROM transactions u WHERE u.related_id=r.id
                          AND u.kind='reversal' AND u.status='posted')
                    GROUP BY a.part_id
                    """, arguments: arguments)
            {
                offsets?[row["part_id"]] = row["total"]
            }
        }
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT p.*,c.parent_id,root.name AS parent_name,
                       coalesce(root.name || ' / ', '') || c.name AS category, g.name AS project
                FROM expense_parts p JOIN expense_splits s ON s.id=p.split_id
                JOIN transactions t ON t.id=s.expense_id
                LEFT JOIN categories c ON c.id=p.category_id LEFT JOIN categories root ON root.id=c.parent_id
                LEFT JOIN projects g ON g.id=p.project_id
                WHERE s.retired_by IS NULL AND (? IS NULL OR t.id=?) AND (? IS NULL OR t.business_day=?)
                ORDER BY s.id,p.ordinal
                """, arguments: arguments)
        var parts: [String: [ExpensePart]] = [:]
        for row in rows {
            guard let kind = ExpensePartKind(rawValue: row["kind"]) else { throw LedgerError.inconsistentData }
            let key: String = row["id"]
            let category = (row["category_id"] as String?).map { LedgerCategory(id: $0, path: row["category"]) }
            let project = (row["project_id"] as String?).map { LedgerProject(id: $0, name: row["project"]) }
            parts[row["split_id"], default: []].append(
                ExpensePart(
                    id: key, kind: kind, name: row["name"], amountFen: row["amount_minor"],
                    category: category, parentID: row["parent_id"], parentName: row["parent_name"],
                    project: project, dueOn: row["due_on"], closedBy: row["closed_by"],
                    recoveries: recoveries[key] ?? []))
        }
        for index in entries.indices {
            if let key = entries[index].splitID {
                let entry = entries[index]
                entries[index].expenseParts = try ExpensePart.allocate(
                    parts[key] ?? [], original: entry, recorded: offsets)
            }
        }
    }

    static func current(_ db: Database, _ expected: LedgerEntry) throws -> LedgerEntry {
        guard let entry = try ManualJournal.entries(db, id: expected.id).first, entry.kind == .expense,
            !entry.isReversed, !expected.isReversed, entry.draft == expected.draft,
            entry.splitID == expected.splitID, entry.mergeID == expected.mergeID,
            entry.refundedFen == expected.refundedFen, entry.classification == expected.classification,
            entry.expenseParts == expected.expenseParts
        else { throw ExpenseError.stale }
        return entry
    }

    static func validate(_ db: Database) throws {
        let bad = try Row.fetchOne(
            db,
            sql: """
                SELECT 1 FROM expense_splits s JOIN transactions e ON e.id=s.expense_id JOIN operations o ON o.id=s.id
                WHERE e.kind<>'expense' OR e.status<>'posted' OR o.action<>'edit' OR o.actor<>'user'
                   OR (SELECT sum(p.amount_minor) FROM expense_parts p WHERE p.split_id=s.id) IS NOT
                      (SELECT -amount_minor FROM postings WHERE transaction_id=e.id AND amount_minor<0)
                   OR (s.retired_by IS NULL AND EXISTS (
                        SELECT 1 FROM transactions u WHERE u.related_id=e.id AND u.kind='reversal' AND u.status='posted'))
                UNION ALL
                SELECT 1 FROM expense_parts p JOIN expense_splits s ON s.id=p.split_id
                JOIN transactions e ON e.id=s.expense_id LEFT JOIN categories c ON c.id=p.category_id
                WHERE c.kind<>'expense' OR p.due_on<e.business_day OR
                    (p.closed_by IS NOT NULL AND (s.retired_by IS NOT NULL OR NOT EXISTS (
                        SELECT 1 FROM operations o JOIN change_log l ON l.operation_id=o.id
                        WHERE o.id=p.closed_by AND o.actor='user' AND o.action='edit'
                          AND l.entity='expense_parts' AND l.entity_id=p.id AND l.field='closed_by' AND l.new_value=o.id)))
                UNION ALL
                SELECT 1 FROM expense_recoveries r
                JOIN expense_parts p ON p.id=r.part_id JOIN expense_splits s ON s.id=p.split_id
                JOIN transactions e ON e.id=s.expense_id JOIN transactions t ON t.id=r.transaction_id
                JOIN operations o ON o.id=r.id
                WHERE p.kind='personal' OR o.actor<>'user' OR o.action<>'edit'
                    OR t.kind<>'income' OR t.status<>'posted' OR t.business_day<e.business_day
                    OR NOT EXISTS (SELECT 1 FROM postings WHERE transaction_id=t.id AND amount_minor=r.amount_minor)
                    OR NOT EXISTS (SELECT 1 FROM change_log WHERE operation_id=o.id AND entity='expense_recoveries'
                        AND entity_id=p.id AND field='transaction_id' AND new_value=t.id)
                    OR NOT EXISTS (SELECT 1 FROM change_log WHERE operation_id=o.id AND entity='planning'
                        AND entity_id=o.id AND field=CASE r.created_entry WHEN 1 THEN 'receiveExpense' ELSE 'linkRecovery' END)
                    OR (r.released_by IS NOT NULL AND NOT EXISTS (
                        SELECT 1 FROM operations u JOIN change_log l ON l.operation_id=u.id
                        WHERE u.id=r.released_by AND u.actor='user' AND u.action='undo'
                          AND (u.undo_of=r.id OR (u.undo_of=t.id AND EXISTS (
                              SELECT 1 FROM transactions v WHERE v.id=u.id AND v.related_id=t.id AND v.kind='reversal'
                                  AND v.status='posted')))
                          AND (r.created_entry=0 OR u.undo_of=t.id)
                          AND l.entity='expense_recoveries' AND l.entity_id=r.id AND l.field='released_by'
                          AND l.new_value=u.id))
                    OR (r.released_by IS NULL AND (
                        s.retired_by IS NOT NULL OR EXISTS (SELECT 1 FROM transactions u WHERE u.related_id=t.id
                            AND u.kind='reversal' AND u.status='posted')
                        OR NOT EXISTS (SELECT 1 FROM postings l JOIN accounts a ON a.id=l.account_id
                            WHERE l.transaction_id=t.id AND l.amount_minor>0 AND a.is_spendable=1)
                        OR EXISTS (SELECT 1 FROM income_occurrences WHERE transaction_id=t.id AND reopened_by IS NULL)
                        OR EXISTS (SELECT 1 FROM fund_events WHERE transaction_id=t.id)))
                UNION ALL
                SELECT 1 FROM expense_groups g JOIN operations o ON o.id=g.id
                WHERE o.actor<>'user' OR o.action<>'edit'
                    OR (SELECT count(*) FROM expense_group_items WHERE group_id=g.id) NOT BETWEEN 2 AND 100
                UNION ALL
                SELECT 1 FROM v_expense_groups g JOIN transactions t ON t.id=g.expense_id
                WHERE t.kind<>'expense' OR t.status<>'posted' OR EXISTS (
                    SELECT 1 FROM transactions u WHERE u.related_id=t.id AND u.kind='reversal' AND u.status='posted')
                UNION ALL
                SELECT 1 FROM v_expense_groups GROUP BY expense_id HAVING count(*)>1
                LIMIT 1
                """)
        guard bad == nil else { throw BackupError.invalid }
        if try db.tableExists("expense_refund_parts") {
            let invalid = try Row.fetchOne(
                db,
                sql: """
                    SELECT 1 FROM expense_refund_parts a
                    JOIN expense_parts p ON p.id=a.part_id JOIN expense_splits s ON s.id=p.split_id
                    JOIN transactions r ON r.id=a.refund_id
                    WHERE r.related_id IS NOT s.expense_id OR r.kind<>'refund' OR r.status<>'posted'
                    UNION ALL
                    SELECT 1 FROM expense_refund_parts a JOIN expense_parts p ON p.id=a.part_id
                    GROUP BY a.refund_id,p.split_id HAVING sum(a.amount_minor) IS NOT
                        (SELECT amount_minor FROM postings WHERE transaction_id=a.refund_id AND amount_minor>0)
                    LIMIT 1
                    """)
            guard invalid == nil else { throw BackupError.invalid }
        }
        // Validate the refund waterfall and per-person caps against the actual
        // journal, including recoveries backed by imported receipts.
        if try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM expense_splits WHERE retired_by IS NULL)") == true {
            do { _ = try ManualJournal.entries(db) } catch { throw BackupError.invalid }
        }
    }
}
