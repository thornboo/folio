import Foundation
import GRDB

enum LegacyQueries {
    static func attachOrigins(_ db: Database, to entries: inout [LedgerEntry]) throws {
        let decoder = JSONDecoder()
        let positions = Dictionary(uniqueKeysWithValues: entries.indices.map { (entries[$0].id, $0) })
        let rows = try Row.fetchCursor(
            db,
            sql: """
                SELECT r.*,e.provider,e.date_only,e.occurred_at,e.merchant_hint,l.transaction_id,l.created_entry
                FROM legacy_rows r JOIN source_events e ON e.id=r.event_id
                JOIN source_links l ON l.event_id=r.event_id AND l.import_id=r.batch_id
                JOIN import_batches b ON b.id=r.batch_id
                WHERE l.unlinked_by IS NULL AND b.undone_by IS NULL ORDER BY r.rowid
                """)
        while let r = try rows.next() {
            guard let i = positions[r["transaction_id"]], let provider = LegacyProvider(rawValue: r["provider"]),
                let seconds: Int64 = r["occurred_at"]
            else {
                throw LedgerError.inconsistentData
            }
            let tags: String = r["tags"]
            let origin = LegacyOrigin(
                batchID: r["batch_id"], provider: provider, sourceRow: r["source_row"], fingerprint: r["fingerprint"],
                sourceKey: r["source_key"], occurrence: r["occurrence"], book: r["book"], account: r["source_account"],
                category: r["source_category"], merchant: r["merchant_hint"], memo: r["memo"],
                project: r["source_project"],
                tags: tags == "[]" ? [] : try decoder.decode([String].self, from: Data(tags.utf8)),
                dateOnly: r["date_only"], seconds: seconds, created: r["created_entry"])
            entries[i].legacyOrigins.append(origin)
        }
    }

    static func batches(_ db: Database) throws -> [LegacyBatch] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT l.*,b.provider,b.duplicate_count,b.skipped_count,b.retained_count,b.undone_by IS NOT NULL AS undone,
                       o.created_at
                FROM legacy_batches l JOIN import_batches b ON b.id=l.id
                JOIN operations o ON o.id=b.operation_id ORDER BY o.rowid DESC
                """)
        guard !rows.isEmpty else { return [] }
        var balances = [String: [LegacyBalance]]()
        for r in try Row.fetchAll(
            db,
            sql: """
                SELECT v.*,a.name,a.kind FROM legacy_balances v JOIN accounts a ON a.id=v.account_id
                ORDER BY v.account_id
                """)
        {
            guard let kind = AccountKind(rawValue: r["kind"]) else { throw LedgerError.inconsistentData }
            balances[r["batch_id"], default: []].append(
                .init(
                    id: r["account_id"], name: r["name"], credit: kind.isCredit,
                    beforeFen: r["before_minor"], afterFen: r["after_minor"]))
        }
        return try rows.map { r in
            guard let provider = LegacyProvider(rawValue: r["provider"]) else { throw LedgerError.inconsistentData }
            let id: String = r["id"]
            let time: Int64 = r["created_at"]
            let totals = LegacyTotals(
                added: r["added"], historical: r["historical"], matched: r["matched"],
                duplicates: r["duplicate_count"], skipped: r["skipped_count"], expenseFen: r["expense_minor"],
                incomeFen: r["income_minor"], transferFen: r["transfer_minor"], cashBeforeFen: r["cash_before"],
                cashAfterFen: r["cash_after"])
            return LegacyBatch(
                id: id, provider: provider, createdAt: Date(timeIntervalSince1970: TimeInterval(time)),
                totals: totals, balances: balances[id] ?? [], undone: r["undone"], retained: r["retained_count"])
        }
    }

    /// Compare receipts to the original postings, never to today's categories,
    /// refunds or links. Those can change independently after a migration.
    static func validate(_ db: Database, batchID: String? = nil) throws {
        let bad = try Bool.fetchOne(
            db,
            sql: """
                WITH originals AS (
                    SELECT r.batch_id,r.event_id,r.historical,l.created_entry AS owned,t.kind,
                           abs(p.amount_minor) AS amount, e.amount_minor AS expected,
                           (b.provider=e.provider AND b.provider IN ('icost','shark') AND b.payload_hash IS NULL
                           AND e.import_id=b.id AND e.external_id IS NULL AND e.occurred_at IS NOT NULL AND t.status='posted'
                           AND (l.created_entry=0 OR (l.operation_id=t.operation_id AND t.occurred_at=e.occurred_at))
                           AND a.disposition=CASE l.created_entry WHEN 1 THEN 'added' ELSE 'matched' END
                           AND e.event_type=CASE t.kind WHEN 'expense' THEN 'debit' WHEN 'income' THEN 'credit'
                                WHEN 'transfer' THEN 'transfer' END
                           AND (b.undone_by IS NULL OR l.unlinked_by IS NOT NULL)
                           AND json_valid(r.tags) AND json_type(r.tags)='array'
                           AND NOT EXISTS (SELECT 1 FROM json_each(r.tags) WHERE type<>'text')) AS valid
                    FROM legacy_rows r JOIN import_batches b ON b.id=r.batch_id
                    JOIN source_events e ON e.id=r.event_id
                    JOIN source_links l ON l.event_id=e.id AND l.import_id=b.id
                    JOIN batch_events a ON a.event_id=e.id AND a.batch_id=b.id
                    JOIN transactions t ON t.id=l.transaction_id
                    JOIN postings p ON p.transaction_id=t.id AND p.account_id=e.account_id
                    WHERE (:batch IS NULL OR b.id=:batch)
                )
                SELECT EXISTS (
                    SELECT 1 FROM legacy_batches k LEFT JOIN originals j ON j.batch_id=k.id
                    WHERE (:batch IS NULL OR k.id=:batch)
                    GROUP BY k.id HAVING count(j.event_id)<>k.added+k.matched OR sum(j.owned)<>k.added
                        OR sum(j.owned*j.historical)<>k.historical OR min(j.valid IS 1 AND j.amount IS j.expected)<>1
                        OR sum(CASE WHEN j.kind='expense' THEN j.owned*j.amount ELSE 0 END)<>k.expense_minor
                        OR sum(CASE WHEN j.kind='income' THEN j.owned*j.amount ELSE 0 END)<>k.income_minor
                        OR sum(CASE WHEN j.kind='transfer' THEN j.owned*j.amount ELSE 0 END)<>k.transfer_minor
                )
                """, arguments: ["batch": batchID])
        guard bad == false else { throw LegacyMigrationError.verification }
        try validateMovements(db, batchID: batchID)
    }

    /// Derive each account's movement from its original journal lines. On a
    /// restoration today's balances may include years of later transactions.
    private static func validateMovements(_ db: Database, batchID: String?) throws {
        let invalid = try Bool.fetchOne(
            db,
            sql: """
                WITH movements AS (
                    SELECT r.batch_id,p.account_id,a.kind IN ('credit_card','pay_later') AS credit,
                        min(r.historical IS (t.business_day<a.known_from OR
                            (t.business_day=a.known_from AND a.opening_through IS NOT NULL
                             AND t.occurred_at<=a.opening_through))) AS consistent,
                        sum(CASE WHEN r.historical=1 THEN 0 ELSE p.amount_minor END) AS delta
                    FROM legacy_rows r JOIN source_events e ON e.id=r.event_id
                    JOIN source_links l ON l.event_id=e.id AND l.import_id=r.batch_id AND l.created_entry=1
                    JOIN transactions t ON t.id=l.transaction_id
                    JOIN postings p ON p.transaction_id=t.id AND (p.account_id=e.account_id OR t.kind='transfer')
                    JOIN accounts a ON a.id=p.account_id
                    WHERE (:batch IS NULL OR r.batch_id=:batch)
                    GROUP BY r.batch_id,p.account_id
                )
                SELECT EXISTS (
                    SELECT 1 FROM movements m LEFT JOIN legacy_balances v USING(batch_id,account_id)
                    WHERE m.consistent<>1 OR v.after_minor-v.before_minor IS NOT
                        CASE WHEN m.credit THEN -m.delta ELSE m.delta END
                    UNION ALL
                    SELECT 1 FROM legacy_balances v LEFT JOIN movements m USING(batch_id,account_id)
                    WHERE (:batch IS NULL OR v.batch_id=:batch) AND m.account_id IS NULL
                    UNION ALL
                    SELECT 1 FROM legacy_batches k LEFT JOIN movements m ON m.batch_id=k.id
                    WHERE (:batch IS NULL OR k.id=:batch)
                    GROUP BY k.id HAVING k.cash_after-k.cash_before <>
                        coalesce(sum(CASE WHEN m.credit THEN 0 ELSE m.delta END),0)
                )
                """, arguments: ["batch": batchID])
        guard invalid == false else { throw LegacyMigrationError.verification }
    }
}
