import Foundation
import GRDB

extension LedgerStore {
    /// The request is bound to every displayed value. Recheck it under the write lock.
    @discardableResult
    func applyBatchCorrection(_ preview: BatchCorrectionPreview) async throws -> String {
        let command = try LedgerCommand(preview.id, date: Date())
        let payload = try BatchCorrectionQueries.encode(preview)
        return try await queue.write { db in
            guard try command.beginPlanChange(db, field: "batchCorrection", values: [payload], action: "edit")
            else { return command.id }
            let snapshot = try Self.snapshot(db, on: Date())
            let change = preview.change
            guard
                try change.preview(
                    in: snapshot, entryIDs: Set(preview.rows.map(\.id)), requestID: preview.id) == preview
            else { throw BatchCorrectionError.stale }
            let entries = Dictionary(uniqueKeysWithValues: snapshot.entries.map { ($0.id, $0) })
            var category: String?
            if let id = change.categoryID, let name = preview.categoryName {
                category = try BudgetQueries.resolve(.init(category: .init(id: id, path: name)), in: db).category?.id
            }
            try db.execute(
                sql: "INSERT INTO batch_corrections(id,item_count,summary) VALUES (?,?,?)",
                arguments: [command.id, preview.rows.count, change.fields.joined(separator: "、")])
            var results = [String: String]()
            try ImportPostings.validate(db) { postings in
                for row in preview.rows {
                    guard let entry = entries[row.id], let detail = entry.classification
                    else { throw BatchCorrectionError.stale }
                    let project = change.projectID == "" ? nil : (change.projectID ?? row.projectID)
                    let reclassify = change.categoryID != nil && category != row.categoryID
                    let result: String
                    if let target = change.accountID, target != row.accountID {
                        result = try Self.moveExpense(
                            db, entry: entry, to: target, category: reclassify ? category : row.categoryID,
                            project: project, locked: reclassify || row.locked, postings: postings)
                    } else {
                        result = row.id
                        if project != row.projectID {
                            try command.setProject(db, line: row.postingID, from: detail, to: project)
                        }
                        if reclassify {
                            try command.reclassify(
                                db, line: row.postingID, name: preview.categoryName, kind: .expense,
                                source: category.map(CategoryInput.preserving) ?? .explicitChoice)
                        }
                    }
                    if let merchant = change.merchant, merchant != row.merchant {
                        let old = try BatchCorrectionQueries.override(db, entry: row.id)
                        try command.log(
                            db, entity: "batch_merchants", key: result, field: "merchant", old: old, new: merchant)
                    } else if row.id != result {
                        try BatchCorrectionQueries.copyMerchant(db, from: row.id, to: result)
                    }
                    results[row.id] = result
                }
            }
            let updated = try Self.snapshot(db, on: Date())
            let index = BatchCorrectionIndex(updated)
            let replacements = Dictionary(uniqueKeysWithValues: updated.entries.map { ($0.id, $0) })
            for row in preview.rows {
                guard let result = results[row.id], let entry = replacements[result] else {
                    throw BatchCorrectionError.stale
                }
                let after = try index.state(entry)
                try db.execute(
                    sql: """
                        INSERT INTO batch_correction_items(batch_id,entry_id,result_id,before_state,after_state)
                        VALUES (?,?,?,?,?)
                        """,
                    arguments: [
                        command.id, row.id, result, try BatchCorrectionQueries.encode(row),
                        try BatchCorrectionQueries.encode(after),
                    ])
            }
            return command.id
        }
    }

    func undoBatchCorrection(_ batchID: String, requestID: UUID = UUID()) async throws {
        let undo = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            if try undo.alreadyApplied(db) {
                guard
                    try String.fetchOne(
                        db,
                        sql: """
                            SELECT b.id FROM operations u JOIN batch_corrections b ON b.id=u.undo_of
                            WHERE u.id=? AND u.action='undo' AND u.actor='user'
                            """, arguments: [undo.id]) == batchID
                else { throw LedgerError.mismatchedRetry }
                return
            }
            let snapshot = try Self.snapshot(db, on: Date())
            guard snapshot.batchCorrections.contains(where: { $0.id == batchID && !$0.undone })
            else { throw BatchCorrectionError.stale }
            let items = try BatchCorrectionQueries.items(db, for: batchID)
            let index = BatchCorrectionIndex(snapshot)
            let entries = Dictionary(uniqueKeysWithValues: snapshot.entries.map { ($0.id, $0) })
            var needed: [String: Int64] = [:]
            for (before, after) in items {
                guard let current = entries[after.id], try index.state(current) == after,
                    before.categoryID.map({ id in snapshot.expenseCategories.contains { $0.id == id } }) ?? true,
                    before.projectID.map({ id in snapshot.projects.contains { $0.id == id } }) ?? true
                else { throw BatchCorrectionError.stale }
                if before.id != after.id {
                    guard let target = snapshot.accounts.first(where: { $0.id == before.accountID }),
                        entries[before.id]?.isReversed == true
                    else { throw BatchCorrectionError.stale }
                    try index.checkMove(current, to: target, in: snapshot)
                    let amount = try sumFen(needed[target.id] ?? 0, before.amount)
                    try BatchCorrection.checkFunds(target, amount: amount, in: snapshot)
                    needed[target.id] = amount
                }
            }
            // Even identical visible values can be owned by a subsequent overlapping batch.
            guard
                try Bool.fetchOne(
                    db,
                    sql: """
                        SELECT EXISTS(
                            SELECT 1 FROM batch_correction_items a JOIN batch_correction_items b ON b.entry_id=a.result_id
                            JOIN operations x ON x.id=a.batch_id JOIN operations y ON y.id=b.batch_id
                            WHERE a.batch_id=? AND y.rowid>x.rowid
                              AND NOT EXISTS (SELECT 1 FROM operations u WHERE u.undo_of=y.id))
                        """, arguments: [batchID]) == false
            else { throw BatchCorrectionError.stale }
            try undo.start(db, action: "undo", undoOf: batchID)
            try ImportPostings.validate(db) { postings in
                for (before, after) in items {
                    guard let current = entries[after.id] else { throw BatchCorrectionError.stale }
                    if before.id != after.id {
                        let id = try Self.moveExpense(
                            db, entry: current, to: before.accountID, category: before.categoryID,
                            project: before.projectID, locked: before.locked, postings: postings)
                        try BatchCorrectionQueries.copyMerchant(db, from: before.id, to: id)
                        try undo.log(
                            db, entity: "batch_correction_items", key: before.id, field: "restored_entry",
                            old: after.id, new: id)
                    } else {
                        try BatchCorrectionQueries.restore(db, before: before, after: after, batch: batchID, undo: undo)
                    }
                }
            }
        }
    }

    /// Posted money lines are immutable. Both the edit and its undo use a real reversal and a fresh journal.
    private static func moveExpense(
        _ db: Database, entry: LedgerEntry, to account: String, category: String?,
        project: String?, locked: Bool, postings: ImportPostings
    ) throws -> String {
        guard
            try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS(SELECT 1 FROM source_links WHERE transaction_id=?
                        UNION ALL SELECT 1 FROM posting_tags g JOIN postings p ON p.id=g.posting_id
                        WHERE p.transaction_id=?)
                    """, arguments: [entry.id, entry.id]) == false
        else { throw BatchCorrectionError.account }
        try reverseEntry(db, command: LedgerCommand(UUID(), date: Date()), transactionID: entry.id, batch: postings)
        let record = try LedgerCommand(UUID(), date: entry.occurredAt)
        var draft = entry.draft
        draft.accountID = account
        draft.category = nil
        try postEntry(db, command: record, input: draft, batch: postings)
        if category != nil || project != nil || locked {
            guard
                let line = try String.fetchOne(
                    db, sql: "SELECT id FROM postings WHERE transaction_id=? AND amount_minor>0", arguments: [record.id]
                )
            else { throw LedgerError.inconsistentData }
            try db.execute(
                sql: """
                    INSERT INTO posting_details(posting_id,category_id,project_id,manually_locked,operation_id)
                    VALUES (?,?,?,?,?)
                    """, arguments: [line, category, project, locked, record.id])
            if let project {
                try record.log(db, entity: "posting_details", key: line, field: "project_id", new: project)
            }
        }
        return record.id
    }
}

enum BatchCorrectionQueries {
    static func apply(_ db: Database, entries: inout [LedgerEntry]) throws {
        let rows = try Row.fetchAll(db, sql: "SELECT entry_id,merchant FROM v_batch_merchants")
        guard !rows.isEmpty else { return }
        let names = Dictionary(uniqueKeysWithValues: rows.map { ($0["entry_id"] as String, $0["merchant"] as String) })
        for i in entries.indices where entries[i].kind == .expense {
            if let value = names[entries[i].id] { entries[i].canonicalMerchant = value }
        }
    }

    static func receipts(_ db: Database) throws -> [BatchCorrectionReceipt] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT b.*,o.created_at,EXISTS(SELECT 1 FROM operations u WHERE u.undo_of=b.id) AS undone
                FROM batch_corrections b JOIN operations o ON o.id=b.id ORDER BY o.rowid DESC
                """
        ).map { row in
            BatchCorrectionReceipt(
                id: row["id"], createdAt: Date(timeIntervalSince1970: TimeInterval(row["created_at"] as Int64)),
                count: row["item_count"], summary: row["summary"], undone: row["undone"])
        }
    }

    static func copyMerchant(_ db: Database, from source: String, to target: String) throws {
        guard let value = try override(db, entry: source) else { return }
        try db.execute(
            sql: """
                INSERT INTO change_log(operation_id,entity,entity_id,field,new_value)
                SELECT id,'batch_merchants',id,'merchant',? FROM transactions WHERE id=? AND kind='expense'
                """, arguments: [value, target])
    }

    fileprivate static func override(_ db: Database, entry: String) throws -> String? {
        try String.fetchOne(db, sql: "SELECT merchant FROM v_batch_merchants WHERE entry_id=?", arguments: [entry])
    }

    fileprivate static func encode(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    /// Verify the immutable journal and the original confirmation, never today's mutable labels.
    fileprivate static func items(_ db: Database, for id: String) throws -> [(
        BatchCorrectionState, BatchCorrectionState
    )] {
        let decoder = JSONDecoder()
        guard
            let header = try Row.fetchOne(
                db,
                sql: """
                    SELECT b.item_count,b.summary,h.new_value FROM batch_corrections b
                    JOIN operations o ON o.id=b.id AND o.actor='user' AND o.action='edit' AND o.grant_id IS NULL
                    JOIN change_log h ON h.operation_id=o.id AND h.entity='planning' AND h.entity_id=o.id
                        AND h.field='batchCorrection' WHERE b.id=?
                    """, arguments: [id]),
            let raw: String = header["new_value"],
            let fields = try? decoder.decode([String].self, from: Data(raw.utf8)), fields.count == 1,
            let preview = try? decoder.decode(BatchCorrectionPreview.self, from: Data(fields[0].utf8)),
            preview.id.uuidString == id, preview.rows.count == (header["item_count"] as Int),
            preview.change.fields.joined(separator: "、") == (header["summary"] as String)
        else { throw BackupError.invalid }
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT i.*,t.business_day,p.id AS original_line,p.amount_minor,pr.id AS new_line,
                       a.account_id AS original_account,ar.account_id AS new_account
                FROM batch_correction_items i
                JOIN transactions t ON t.id=i.entry_id AND t.kind='expense' AND t.status='posted'
                JOIN transactions r ON r.id=i.result_id AND r.kind='expense' AND r.status='posted'
                JOIN postings p ON p.transaction_id=t.id AND p.amount_minor>0
                JOIN postings a ON a.transaction_id=t.id AND a.amount_minor=-p.amount_minor
                JOIN postings pr ON pr.transaction_id=r.id AND pr.amount_minor=p.amount_minor
                JOIN postings ar ON ar.transaction_id=r.id AND ar.amount_minor=-p.amount_minor
                WHERE i.batch_id=? AND t.business_day=r.business_day AND t.occurred_at=r.occurred_at
                  AND t.channel IS r.channel AND t.memo IS r.memo
                  AND (t.id=r.id OR (a.account_id<>ar.account_id AND EXISTS (
                      SELECT 1 FROM transactions u WHERE u.related_id=t.id AND u.kind='reversal' AND u.status='posted')))
                ORDER BY i.rowid
                """, arguments: [id])
        guard rows.count == preview.rows.count else { throw BackupError.invalid }
        return try zip(rows, preview.rows).map { row, expected in
            let beforeText: String = row["before_state"]
            let afterText: String = row["after_state"]
            guard let before = try? decoder.decode(BatchCorrectionState.self, from: Data(beforeText.utf8)),
                let after = try? decoder.decode(BatchCorrectionState.self, from: Data(afterText.utf8)),
                before == expected, before.id == (row["entry_id"] as String), after.id == (row["result_id"] as String),
                before.day == (row["business_day"] as String), before.day == after.day,
                before.postingID == (row["original_line"] as String), after.postingID == (row["new_line"] as String),
                before.accountID == (row["original_account"] as String),
                after.accountID == (row["new_account"] as String),
                before.amount == (row["amount_minor"] as Int64), before.amount == after.amount,
                after.accountID == (preview.change.accountID ?? before.accountID), before.links == after.links,
                before.operationID != nil || (!before.locked && before.categoryID == nil && before.projectID == nil)
            else { throw BackupError.invalid }
            return (before, after)
        }
    }

    static func validate(_ db: Database) throws {
        let invalid = try Row.fetchOne(
            db,
            sql: """
                SELECT 1 FROM change_log h WHERE h.entity='planning' AND h.field='batchCorrection'
                    AND NOT EXISTS (SELECT 1 FROM batch_corrections b WHERE b.id=h.operation_id AND b.id=h.entity_id)
                UNION ALL
                SELECT 1 FROM change_log h JOIN operations o ON o.id=h.operation_id
                LEFT JOIN transactions t ON t.id=h.entity_id
                WHERE h.entity='batch_merchants' AND (
                    h.field<>'merchant' OR o.actor<>'user' OR t.kind IS NOT 'expense'
                    OR (h.new_value IS NOT NULL AND length(trim(h.new_value))=0)
                    OR NOT (
                        (o.action='record' AND o.id=t.id AND h.new_value IS NOT NULL)
                        OR (o.action='edit' AND h.new_value IS NOT NULL AND EXISTS (
                            SELECT 1 FROM batch_correction_items i WHERE i.batch_id=o.id AND i.result_id=t.id))
                        OR (o.action='undo' AND EXISTS (
                            SELECT 1 FROM change_log prior WHERE prior.operation_id=o.undo_of
                              AND prior.entity=h.entity AND prior.entity_id=t.id AND prior.field=h.field
                              AND prior.new_value IS h.old_value AND prior.old_value IS h.new_value))
                    ))
                UNION ALL
                SELECT 1 FROM batch_correction_items i JOIN operations u ON u.undo_of=i.batch_id
                WHERE u.actor<>'user' OR u.action<>'undo' OR (
                    i.entry_id<>i.result_id AND NOT EXISTS (
                        SELECT 1 FROM change_log h JOIN transactions t ON t.id=h.new_value
                        JOIN transactions original ON original.id=i.entry_id
                        JOIN postings a ON a.transaction_id=original.id AND a.amount_minor<0
                        JOIN postings b ON b.transaction_id=t.id AND b.account_id=a.account_id
                          AND b.amount_minor=a.amount_minor
                        WHERE h.operation_id=u.id AND h.entity='batch_correction_items' AND h.entity_id=i.entry_id
                          AND h.field='restored_entry' AND h.old_value=i.result_id AND t.kind='expense'
                          AND t.status='posted' AND t.business_day=original.business_day
                          AND t.occurred_at=original.occurred_at AND t.memo IS original.memo
                          AND t.channel IS original.channel AND EXISTS (
                              SELECT 1 FROM transactions r WHERE r.related_id=i.result_id AND r.kind='reversal'
                                AND r.status='posted')))
                LIMIT 1
                """)
        guard invalid == nil else { throw BackupError.invalid }
        for id in try String.fetchAll(db, sql: "SELECT id FROM batch_corrections") {
            _ = try items(db, for: id)
        }
    }

    fileprivate static func restore(
        _ db: Database, before: BatchCorrectionState, after: BatchCorrectionState, batch: String, undo: LedgerCommand
    ) throws {
        if before.operationID != after.operationID || before.projectID != after.projectID {
            if let owner = before.operationID {
                try db.execute(
                    sql: """
                        INSERT INTO posting_details(posting_id,category_id,project_id,manually_locked,operation_id)
                        VALUES (?,?,?,?,?) ON CONFLICT(posting_id) DO UPDATE SET
                            category_id=excluded.category_id,project_id=excluded.project_id,
                            manually_locked=excluded.manually_locked,operation_id=excluded.operation_id
                        """, arguments: [before.postingID, before.categoryID, before.projectID, before.locked, owner])
            } else {
                try db.execute(sql: "DELETE FROM posting_details WHERE posting_id=?", arguments: [before.postingID])
            }
        }
        if let row = try Row.fetchOne(
            db,
            sql: """
                SELECT old_value,new_value FROM change_log WHERE operation_id=? AND entity='batch_merchants'
                  AND entity_id=? AND field='merchant'
                """, arguments: [batch, before.id])
        {
            try undo.log(
                db, entity: "batch_merchants", key: before.id, field: "merchant",
                old: row["new_value"], new: row["old_value"])
        }
    }
}
