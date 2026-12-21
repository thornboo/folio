import Foundation
import GRDB

extension LedgerStore {
    /// A preview only reads a snapshot. Its proposals are rechecked under the commit's write lock.
    func previewImport(_ document: StatementDocument, options: ImportOptions = .init()) async throws -> ImportPreview {
        try await queue.read { db in try ImportQueries.preview(db, document: document, options: options) }
    }
}

enum ImportQueries {
    static func preview(_ db: Database, document: StatementDocument, options: ImportOptions) throws -> ImportPreview {
        try planner(db, document: document).preview(options: options)
    }

    static func planner(_ db: Database, document: StatementDocument) throws -> ImportPlanner {
        let today = BusinessDay.local(Date())
        guard let window = PlanningWindow(today: today, cadence: try PlanningQueries.settings(db).cadence) else {
            throw PlanningError.invalidDate
        }
        // Include inactive versions too. A historical guess must never stand in for
        // a stopped, expired, exhausted or not-yet-reauthorized rule.
        let sources = try Row.fetchAll(
            db, sql: "SELECT DISTINCT account_id,merchant FROM agent_rule_versions WHERE provider=? AND scope=?",
            arguments: [document.source.rawValue, document.scope])
        return ImportPlanner(
            document: document,
            accounts: try ImportAccount.choices(LedgerStore.cashAccounts(db), CreditQueries.accounts(db)),
            entries: try ManualJournal.entries(db),
            bills: try PlanningQueries.outstandingBills(db, before: window.endExclusive),
            evidence: try evidence(db, includeUndone: true),
            ruleSources: Set(
                sources.map { RuleSource.key($0["account_id"], document.source, document.scope, $0["merchant"]) }),
            imageBatches: try Set(
                String.fetchAll(
                    db,
                    sql: """
                        SELECT operation_id FROM change_log WHERE entity='import_batches' AND field='image_import'
                        """)))
    }

    static func evidence(_ db: Database, id: String? = nil, transaction: String? = nil, includeUndone: Bool = false)
        throws -> [ImportEvidence]
    {
        var sql = """
            WITH live_owners AS (
                SELECT o.event_id, o.transaction_id FROM source_links o
                WHERE o.created_entry=1 AND NOT EXISTS (
                    SELECT 1 FROM transactions r WHERE r.related_id=o.transaction_id
                        AND r.kind='reversal' AND r.status='posted'
                )
            ), notice_orders AS MATERIALIZED (
                SELECT n.provider, n.external_id, proof.old_value AS bank_id, owner.transaction_id
                FROM source_events n JOIN live_owners owner ON owner.event_id=n.id
                JOIN change_log proof ON proof.operation_id=n.import_id AND proof.entity_id=n.id
                    AND proof.entity='source_events' AND proof.field='notice_pair'
            ), active_orders AS MATERIALIZED (
                SELECT id,provider,source_scope,external_id,event_type='refund' AS refund,amount_minor
                FROM source_events WHERE import_id IS NOT NULL AND external_id IS NOT NULL
                    AND (state='accepted' OR id IN (SELECT event_id FROM live_owners))
            )
            SELECT e.*, b.undone_by IS NOT NULL AS undone, l.id AS link_id, l.transaction_id,
                pair.old_value AS bank_order, pair.new_value AS bank_seconds,
                CASE WHEN e.state='pending' AND e.external_id IS NOT NULL AND e.event_type<>'refund' THEN (
                    SELECT n.transaction_id FROM notice_orders n
                    WHERE (e.provider=n.provider AND e.external_id=n.external_id)
                        OR (e.provider='bank' AND e.external_id=n.bank_id)
                ) END AS notice_target,
                EXISTS (SELECT 1 FROM source_links o WHERE o.transaction_id=l.transaction_id
                        AND o.created_entry=1 AND o.event_id=e.id AND o.import_id=e.import_id) AS created_entry,
                e.id IN (SELECT event_id FROM live_owners) AS has_active_entry,
                CASE WHEN e.state='pending' AND e.external_id IS NOT NULL THEN (
                    SELECT v.amount_minor FROM active_orders v
                    WHERE v.provider=e.provider AND v.source_scope=e.source_scope AND v.external_id=e.external_id
                        AND v.refund=(e.event_type='refund') AND v.id<>e.id
                ) END AS accepted_amount
            FROM source_events e JOIN import_batches b ON b.id=e.import_id
            LEFT JOIN source_links l ON l.event_id=e.id AND l.unlinked_by IS NULL
            LEFT JOIN change_log pair ON pair.operation_id=e.import_id AND pair.entity='source_events'
                AND pair.entity_id=e.id AND pair.field='notice_pair'
            WHERE b.payload_hash IS NOT NULL
            """
        if !includeUndone { sql += " AND b.undone_by IS NULL" }
        var arguments: StatementArguments = []
        if let id {
            sql += " AND e.id=?"
            arguments = [id]
        } else if let transaction {
            sql += " AND l.transaction_id=?"
            arguments = [transaction]
        }
        sql += " ORDER BY e.received_at DESC, e.rowid DESC"
        return try Row.fetchAll(db, sql: sql, arguments: arguments).map(evidence(from:))
    }

    /// Called in the same transaction that inserted this entry and its owner.
    /// No need to rebuild the ledger-wide set of active orders for each new row.
    static func newEvidence(_ db: Database, transaction: String, batch: String) throws -> ImportEvidence {
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT e.*, 0 AS undone, l.id AS link_id, l.transaction_id, 1 AS created_entry,
                           1 AS has_active_entry, NULL AS accepted_amount, NULL AS bank_order,
                           NULL AS bank_seconds, NULL AS notice_target
                    FROM source_links l JOIN source_events e ON e.id=l.event_id AND e.import_id=l.import_id
                    WHERE l.transaction_id=? AND l.import_id=? AND l.created_entry=1 AND l.unlinked_by IS NULL
                    """, arguments: [transaction, batch])
        else { throw ImportError.stale }
        return try evidence(from: row)
    }

    private static func evidence(from row: Row) throws -> ImportEvidence {
        guard let provider = StatementSource(rawValue: row["provider"]),
            let kind = EvidenceKind(rawValue: row["event_type"]),
            let time: Int64 = row["occurred_at"], let amount: Int64 = row["amount_minor"]
        else { throw LedgerError.inconsistentData }
        let reason = (row["review_reason"] as String?).flatMap(ImportReason.init(rawValue:))
        let line = StatementLine(
            id: row["id"], row: 0, kind: kind,
            direction: (row["direction"] as String?).flatMap(StatementLine.Direction.init(rawValue:)),
            amountFen: amount, date: Date(timeIntervalSince1970: TimeInterval(time)), dateOnly: row["date_only"],
            merchant: row["merchant_hint"] ?? provider.name, method: row["method_hint"] ?? "未注明方式",
            category: row["category_hint"], externalID: row["external_id"], reason: reason,
            identifiedMerchant: row["identified_merchant"] ?? false)
        var proof: NoticeReceipt?
        if let order: String = row["bank_order"], let time: String = row["bank_seconds"],
            let seconds = Int64(time), order.utf8.count == 64, (0...253_402_300_799).contains(seconds),
            row["source_scope"] as String == NoticeReceipt.scope
        {
            proof = NoticeReceipt(bankOrder: order, bankSeconds: seconds)
        }
        return ImportEvidence(
            batchID: row["import_id"], source: provider, scope: row["source_scope"], line: line,
            accountID: row["account_id"], reason: reason, conflictsWith: row["revision_of"],
            acceptedVersionFen: row["accepted_amount"],
            linkID: row["link_id"], transactionID: row["transaction_id"],
            createdEntry: row["created_entry"], hasActiveEntry: row["has_active_entry"], state: row["state"],
            undone: row["undone"], notice: proof, noticeTargetID: row["notice_target"])
    }

    static func inbox(_ db: Database) throws -> ImportInbox {
        let history = try evidence(db, includeUndone: true)
        let rows = history.filter { !$0.undone }
        let links = Dictionary(grouping: rows.filter { $0.transactionID != nil }) { $0.transactionID ?? "" }
        let groups = Dictionary(grouping: rows, by: \.batchID)
        let automatic = try Row.fetchAll(
            db,
            sql: """
                SELECT h.operation_id, h.entity_id, e.merchant_hint, e.amount_minor, a.name
                FROM change_log h JOIN source_events e ON e.id=h.entity_id
                JOIN import_batches b ON b.id=h.operation_id AND b.undone_by IS NULL
                LEFT JOIN accounts a ON a.id=e.account_id
                WHERE h.entity='source_events' AND h.field='standing_expense'
                ORDER BY e.occurred_at DESC
                """)
        let expenses = Dictionary(grouping: automatic, by: { $0["operation_id"] as String }).mapValues { rows in
            rows.map { row in
                StandingExpense(
                    id: row["entity_id"], merchant: row["merchant_hint"] ?? "支出",
                    account: row["name"] ?? "原账户", amountFen: row["amount_minor"])
            }
        }
        let batches = try Row.fetchAll(
            db,
            sql: """
                SELECT b.*,o.created_at,
                    (SELECT new_value FROM change_log h WHERE h.operation_id=b.id AND h.entity='import_batches'
                       AND h.entity_id=b.id AND h.field='reconciliation') AS reconciliation,
                    EXISTS(SELECT 1 FROM change_log h WHERE h.operation_id=b.id AND h.entity='import_batches'
                       AND h.entity_id=b.id AND h.field='standing_import') AS standing,
                    EXISTS(SELECT 1 FROM change_log h WHERE h.operation_id=b.id AND h.entity='import_batches'
                       AND h.entity_id=b.id AND h.field='mail_delivery') AS mail_delivery,
                    EXISTS(SELECT 1 FROM change_log h WHERE h.operation_id=b.id AND h.entity='source_events'
                       AND h.field='notice_pair') AS from_notices,
                    (SELECT new_value FROM change_log h WHERE h.operation_id=b.id AND h.entity='import_batches'
                       AND h.entity_id=b.id AND h.field='image_import') AS image_import
                FROM import_batches b JOIN operations o ON o.id=b.operation_id
                WHERE b.payload_hash IS NOT NULL ORDER BY o.created_at DESC, b.rowid DESC
                """
        ).map { row -> ImportBatch in
            guard let source = StatementSource(rawValue: row["provider"]) else { throw LedgerError.inconsistentData }
            let id: String = row["id"]
            let items = groups[id] ?? []
            let time: Int64 = row["created_at"]
            let origin: String? = row["image_import"]
            return ImportBatch(
                id: id, source: source, createdAt: Date(timeIntervalSince1970: TimeInterval(time)),
                undone: (row["undone_by"] as String?) != nil, added: items.count { $0.createdEntry },
                matched: items.count { $0.transactionID != nil && !$0.createdEntry },
                pending: items.count { $0.isPending }, ignored: items.count { $0.state == "ignored" },
                duplicate: row["duplicate_count"], skipped: row["skipped_count"], retained: row["retained_count"],
                fromImages: origin != nil, authorizedImages: origin == "authorized",
                standing: (row["standing"] as Bool) ? expenses[id, default: []] : nil,
                reconciliationID: row["reconciliation"], fromMailbox: row["mail_delivery"],
                fromNotices: row["from_notices"])
        }
        return ImportInbox(
            pending: rows.filter(\.isPending), batches: batches, linked: links,
            retiredNotices: history.filter { $0.notice != nil && ($0.undone || $0.state == "ignored") })
    }
}
