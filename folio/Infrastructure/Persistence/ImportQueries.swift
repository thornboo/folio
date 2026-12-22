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
        var entries = try ManualJournal.entries(db)
        try LegacyQueries.attachOrigins(db, to: &entries)
        return ImportPlanner(
            document: document,
            accounts: try ImportAccount.choices(LedgerStore.cashAccounts(db), CreditQueries.accounts(db)),
            entries: entries,
            bills: try PlanningQueries.outstandingBills(db, before: window.endExclusive),
            evidence: try evidence(db, includeUndone: true),
            ruleSources: Set(
                sources.map { RuleSource.key($0["account_id"], document.source, document.scope, $0["merchant"]) }),
            imageBatches: try Set(
                String.fetchAll(
                    db,
                    sql: """
                        SELECT operation_id FROM change_log WHERE entity='import_batches' AND field='image_import'
                        """)),
            funds: try FundQueries.items(db))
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
            ), notice_keys AS MATERIALIZED (
                SELECT n.id AS pair, n.provider, n.external_id FROM change_log proof
                JOIN source_events n ON n.id=proof.entity_id AND n.import_id=proof.operation_id
                WHERE proof.entity='source_events' AND proof.field='notice_pair'
                UNION ALL
                SELECT entity_id, 'bank', old_value FROM change_log
                WHERE entity='source_events' AND field='notice_pair'
            ), notice_orders AS MATERIALIZED (
                -- A user may undo the provisional charge and later record one
                -- export manually. Both order numbers still refer to that payment.
                SELECT k.pair, owner.transaction_id
                FROM notice_keys k JOIN source_events x
                    ON x.provider=k.provider AND x.external_id=k.external_id AND x.event_type<>'refund'
                JOIN live_owners owner ON owner.event_id=x.id
                WHERE x.id=k.pair OR x.source_scope='\(FamiliarMerchants.defaultScope)'
                UNION
                SELECT k.pair, l.transaction_id
                FROM notice_keys k JOIN source_events x
                    ON x.provider=k.provider AND x.external_id=k.external_id AND x.event_type<>'refund'
                JOIN source_links l ON l.event_id=x.id AND l.unlinked_by IS NULL
                WHERE x.source_scope='\(FamiliarMerchants.defaultScope)' AND x.state='accepted'
                    AND NOT EXISTS (SELECT 1 FROM transactions r WHERE r.related_id=l.transaction_id
                        AND r.kind='reversal' AND r.status='posted')
            ), active_orders AS MATERIALIZED (
                SELECT id,provider,source_scope,external_id,event_type='refund' AS refund,amount_minor
                FROM source_events WHERE import_id IS NOT NULL AND external_id IS NOT NULL
                    AND (state='accepted' OR id IN (SELECT event_id FROM live_owners))
            )
            SELECT e.*, b.undone_by IS NOT NULL AS undone, l.id AS link_id, l.transaction_id,
                linked.created_at AS linked_at, COALESCE(l.created_entry, 0) AS created_on_link,
                pair.old_value AS bank_order, pair.new_value AS bank_seconds,
                pair.entity_id IS NOT NULL AND EXISTS (
                    SELECT 1 FROM change_log h WHERE h.operation_id=e.import_id AND h.entity='source_events'
                        AND h.entity_id=e.id AND h.field='notice_confirmation'
                ) AS notice_confirmed,
                l.transaction_id IS NOT NULL AND EXISTS (
                    SELECT 1 FROM change_log h WHERE h.operation_id=e.import_id AND h.entity='source_events'
                        AND h.entity_id=e.id AND h.field='notice_settlement' AND h.new_value=l.transaction_id
                ) AS notice_settled,
                CASE WHEN e.state='pending' AND e.external_id IS NOT NULL AND e.event_type<>'refund' THEN (
                    SELECT CASE WHEN COUNT(DISTINCT n.transaction_id)>1 THEN '' ELSE MIN(n.transaction_id) END
                    FROM notice_keys k JOIN notice_orders n ON n.pair=k.pair
                    WHERE e.provider=k.provider AND e.external_id=k.external_id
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
            LEFT JOIN operations linked ON linked.id=l.operation_id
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
                           NULL AS bank_seconds, NULL AS notice_target, 0 AS notice_confirmed, 0 AS notice_settled,
                           NULL AS linked_at, 1 AS created_on_link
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
            proof = NoticeReceipt(bankOrder: order, bankSeconds: seconds, confirmed: row["notice_confirmed"])
        }
        let linked: Int64? = row["linked_at"]
        return ImportEvidence(
            batchID: row["import_id"], source: provider, scope: row["source_scope"], line: line,
            accountID: row["account_id"], reason: reason, conflictsWith: row["revision_of"],
            acceptedVersionFen: row["accepted_amount"],
            linkID: row["link_id"], transactionID: row["transaction_id"],
            createdEntry: row["created_entry"], hasActiveEntry: row["has_active_entry"], state: row["state"],
            undone: row["undone"], notice: proof, noticeTargetID: row["notice_target"],
            settlesNotice: row["notice_settled"],
            linkedAt: linked.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            createdOnLink: row["created_on_link"])
    }

    static func inbox(_ db: Database) throws -> ImportInbox {
        let history = try evidence(db, includeUndone: true)
        let rows = history.filter { !$0.undone }
        let links = Dictionary(grouping: rows.filter { $0.transactionID != nil }) { $0.transactionID ?? "" }
        let groups = Dictionary(grouping: rows, by: \.batchID)
        let automatic = try Row.fetchAll(
            db,
            sql: """
                -- A manually re-recorded event can acquire a second owner after
                -- a reversal. Only its original owner used the standing grant.
                WITH initial AS (
                    SELECT import_id, event_id, MIN(rowid) AS original
                    FROM source_links WHERE created_entry=1 GROUP BY import_id, event_id
                )
                SELECT h.operation_id, h.entity_id, e.merchant_hint, e.amount_minor, a.name, b.provider,
                    owner.transaction_id, EXISTS (
                        SELECT 1 FROM transactions r WHERE r.related_id=owner.transaction_id
                            AND r.kind='reversal' AND r.status='posted'
                    ) AS reversed
                FROM change_log h JOIN source_events e ON e.id=h.entity_id
                JOIN import_batches b ON b.id=h.operation_id AND b.undone_by IS NULL
                JOIN initial i ON i.import_id=b.id AND i.event_id=e.id
                JOIN source_links owner ON owner.rowid=i.original
                LEFT JOIN accounts a ON a.id=e.account_id
                WHERE h.entity='source_events' AND h.field='standing_expense'
                ORDER BY e.occurred_at DESC
                """)
        let expenses = Dictionary(grouping: automatic, by: { $0["operation_id"] as String }).mapValues { rows in
            rows.map { row in
                StandingExpense(
                    id: row["entity_id"], merchant: row["merchant_hint"] ?? "支出",
                    account: row["name"] ?? "原账户", amountFen: row["amount_minor"],
                    source: StatementSource(rawValue: row["provider"]), transactionID: row["transaction_id"],
                    batchID: row["operation_id"], reversed: row["reversed"])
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
