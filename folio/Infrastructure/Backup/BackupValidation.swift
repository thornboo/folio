import Foundation
import GRDB

/// Authentication proves knowledge of a password, not that the sender supplied a folio database.
/// No app migrations, views or write triggers run on an unfamiliar schema.
enum BackupValidation {
    static func inspect(_ file: URL) throws -> Int {
        var config = Configuration()
        config.readonly = true
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA trusted_schema=OFF; PRAGMA cell_size_check=ON")
        }
        let reader = try DatabaseQueue(path: file.path, configuration: config)
        defer { try? reader.close() }
        return try reader.read { db in
            guard let version = try Int.fetchOne(db, sql: "PRAGMA user_version"), version > 0 else {
                throw BackupError.invalid
            }
            guard version <= LedgerStore.migrations.count else { throw BackupError.newerLedger }
            // A reused URL may still cache the file size from before an in-place migration.
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            let fileSize = (attributes[.size] as? NSNumber)?.intValue
            guard let pageCount = try Int.fetchOne(db, sql: "PRAGMA page_count"),
                let pageSize = try Int.fetchOne(db, sql: "PRAGMA page_size"), pageSize > 0,
                pageCount > 0, pageCount <= BackupFiles.maximumDatabaseBytes / pageSize,
                pageCount * pageSize == fileSize
            else { throw BackupError.invalid }
            try checkSchema(db, version: version)
            guard try String.fetchAll(db, sql: "PRAGMA integrity_check(1)") == ["ok"],
                try Row.fetchOne(db, sql: "PRAGMA foreign_key_check") == nil
            else { throw BackupError.invalid }
            try checkBalances(db)
            if version >= 14 {
                try checkIncomePlans(db)
            } else if version >= 2 {
                try checkScheduleSize(db)
            }
            if version >= 3 { try checkImportLinks(db) }
            if version >= 5 { try checkWishLinks(db) }
            if version >= 6 { try checkSavings(db) }
            if version >= 7 { try checkAgentReceipts(db, version: version) }
            if version >= 8 { try checkAgentRules(db) }
            if version >= 11 { try checkReconciliation(db) }
            if version >= 12 { try checkFunds(db) }
            if version >= 13 { try checkFinancing(db) }
            if version >= 15 { try BudgetQueries.validate(db) }
            if version >= 16 { try SubscriptionQueries.validate(db) }
            if version >= 17 {
                try ExpenseQueries.validate(db)
                try MerchantQueries.validate(db)
            }
            if version >= 18 { try BatchCorrectionQueries.validate(db) }
            if version >= 20 { try LegacyQueries.validate(db) }
            return version
        }
    }

    // Balance alone cannot prove that a repayment was applied to the right contract.
    private static func checkFinancing(_ db: Database) throws {
        let invalid = try Row.fetchOne(
            db,
            sql: """
                WITH terms AS (
                    SELECT plan_id, count(*) AS n, min(sequence) AS first, max(sequence) AS last,
                           min(principal_minor) AS smallest, sum(principal_minor) AS principal,
                           count(due_on) AS dates, min(due_on) AS first_due
                    FROM installments GROUP BY plan_id
                )
                SELECT 1 FROM financing_contracts f JOIN debt_plans d ON d.id=f.id
                JOIN accounts a ON a.id=d.account_id JOIN operations o ON o.id=f.id
                LEFT JOIN accounts c ON c.id=d.pay_from_id LEFT JOIN terms s ON s.plan_id=f.id
                LEFT JOIN operations u ON u.undo_of=f.id
                WHERE s.n IS NULL OR s.n NOT BETWEEN 1 AND 360 OR s.first<>1 OR s.last<>s.n OR s.smallest<=0
                  OR s.first_due<f.business_day OR (s.dates<>s.n AND (s.n<>1 OR f.kind NOT IN ('borrow','lend')))
                  OR o.actor<>'user' OR u.id IS NOT f.cancelled_by OR c.is_spendable IS NOT 1
                  OR (f.kind IN ('purchase','statement') AND (
                      s.n<2 OR o.action<>'plan' OR a.kind NOT IN ('credit_card','pay_later') OR d.origin_id IS NOT NULL
                      OR s.principal IS NOT (SELECT sum(amount_minor) FROM financing_sources WHERE plan_id=f.id)))
                  OR (f.kind NOT IN ('purchase','statement') AND (
                      o.action<>'record' OR d.origin_id IS NOT f.id
                      OR a.kind<>CASE f.kind WHEN 'consumer' THEN 'consumer_loan'
                                    WHEN 'borrow' THEN 'personal_payable' ELSE 'receivable' END
                      OR NOT EXISTS (SELECT 1 FROM transactions t JOIN postings p ON p.transaction_id=t.id
                          WHERE t.id=f.id AND t.business_day=f.business_day AND t.occurred_at=f.started_at
                            AND t.kind=CASE f.kind WHEN 'lend' THEN 'loan_out' ELSE 'loan_draw' END
                            AND p.account_id=c.id AND p.amount_minor=CASE f.kind WHEN 'lend' THEN -s.principal ELSE s.principal END
                            AND (SELECT count(*) FROM postings WHERE transaction_id=t.id)=2)))
                UNION ALL
                SELECT 1 FROM v_financed_sources s JOIN financing_contracts f ON f.id=s.plan_id
                JOIN debt_plans d ON d.id=f.id LEFT JOIN installments i ON i.id=s.source_id
                LEFT JOIN debt_plans original ON original.id=i.plan_id
                WHERE original.account_id IS NOT d.account_id OR i.principal_minor<s.amount_minor
                  OR (f.kind='purchase' AND s.source_id<>f.source_id)
                  OR (f.kind='statement' AND i.statement_id IS NOT f.source_id)
                UNION ALL
                SELECT 1 FROM v_financed_sources GROUP BY source_id HAVING count(*)>1
                UNION ALL
                SELECT 1 FROM v_financing_returns r LEFT JOIN v_financed_sources s
                    ON s.plan_id=r.plan_id AND s.source_id=r.purchase_id
                GROUP BY r.plan_id,r.purchase_id HAVING s.amount_minor IS NULL OR sum(r.amount_minor)>s.amount_minor
                UNION ALL
                SELECT 1 FROM v_financing_returns r LEFT JOIN postings p
                    ON p.transaction_id=r.refund_id AND p.account_id=r.account_id
                GROUP BY r.refund_id HAVING p.amount_minor IS NULL OR sum(r.amount_minor)>p.amount_minor
                UNION ALL
                SELECT 1 FROM financing_waivers w JOIN financing_contracts f ON f.id=w.plan_id
                JOIN operations o ON o.id=w.id LEFT JOIN operations u ON u.undo_of=o.id
                WHERE f.kind NOT IN ('purchase','statement') OR o.actor<>'user' OR o.action<>'plan'
                  OR (f.cancelled_by IS NOT NULL AND u.id IS NULL)
                  OR NOT EXISTS (SELECT 1 FROM installment_adjustments a JOIN installments i ON i.id=a.installment_id
                                 WHERE a.operation_id=w.id AND i.plan_id=w.plan_id AND a.amount_minor<0)
                UNION ALL
                SELECT 1 FROM financing_payments m JOIN financing_contracts f ON f.id=m.plan_id
                JOIN transactions t ON t.id=m.id JOIN debt_plans d ON d.id=m.plan_id
                JOIN postings p ON p.transaction_id=m.id JOIN accounts a ON a.id=p.account_id
                LEFT JOIN installments i ON i.id=p.installment_id
                GROUP BY m.id HAVING t.kind<>CASE f.kind WHEN 'lend' THEN 'collection' ELSE 'repayment' END
                  OR t.occurred_at<f.started_at OR count(*) FILTER (WHERE p.component IS NULL)<>1
                  OR (SELECT count(*) FROM operations u WHERE u.undo_of=m.id) IS NOT
                     (SELECT count(*) FROM transactions r WHERE r.kind='reversal' AND r.related_id=m.id)
                  OR count(*) FILTER (WHERE p.component IS NULL AND a.is_spendable=1)<>1
                  OR count(*) FILTER (WHERE p.component IS NOT NULL AND (
                      i.plan_id<>f.id OR (p.amount_minor<0)<>(f.kind='lend')
                      OR (p.component='principal' AND p.account_id<>d.account_id)
                      OR (p.component<>'principal' AND a.kind<>CASE f.kind WHEN 'lend' THEN 'income' ELSE 'expense' END)))>0
                  OR (f.cancelled_by IS NOT NULL AND NOT EXISTS (
                      SELECT 1 FROM transactions r WHERE r.related_id=m.id AND r.kind='reversal'))
                UNION ALL
                SELECT 1 FROM postings p JOIN installments i ON i.id=p.installment_id
                JOIN financing_contracts f ON f.id=i.plan_id JOIN transactions t ON t.id=p.transaction_id
                WHERE t.kind<>'reversal' AND NOT EXISTS (
                    SELECT 1 FROM financing_payments m WHERE m.id=t.id AND m.plan_id=f.id)
                LIMIT 1
                """)
        guard invalid == nil else { throw BackupError.invalid }
    }

    private static func checkFunds(_ db: Database) throws {
        // A structurally valid SQLite file can still be missing a hold or a deposit leg.
        // Recalculate from posted journals, including reversals, before accepting it.
        let invalid = try Row.fetchOne(
            db,
            sql: """
                WITH deposits AS (
                    SELECT id, account_id, -amount_minor AS delta, 0 AS reversed
                    FROM fund_items WHERE kind='deposit'
                    UNION ALL
                    SELECT e.id, f.account_id, f.amount_minor, e.reversed FROM v_fund_events e
                    JOIN fund_items f ON f.id=e.item_id WHERE f.kind='deposit'
                )
                SELECT 1 FROM v_fund_progress f LEFT JOIN holds h ON h.id=f.id
                WHERE f.settled_minor>f.amount_minor OR f.started_at NOT BETWEEN -62135596800 AND 253402300799
                  OR ((f.kind IN ('hold','preauthorization','expense'))<>(h.id IS NOT NULL))
                  OR (h.id IS NOT NULL AND (h.account_id<>f.account_id OR h.amount_minor<>f.amount_minor
                      OR h.started_at<>f.started_at OR (h.ended_at IS NULL)<>f.is_open
                      OR h.settled_by IS NOT f.settled_by))
                UNION ALL
                SELECT 1 FROM transactions t JOIN operations o ON o.id=t.operation_id
                WHERE t.kind='transfer' AND o.action='reconcile'
                  AND NOT EXISTS (SELECT 1 FROM deposits d WHERE d.id=t.id)
                UNION ALL
                SELECT 1 FROM v_fund_progress WHERE kind='refund' AND is_open=1
                    GROUP BY expense_id HAVING count(*)>1
                UNION ALL
                SELECT 1 FROM v_fund_progress f JOIN cash_commitments c ON c.id=f.bill_id
                WHERE c.amount_minor<>f.amount_minor OR c.direction<>'out'
                    OR ((f.is_open OR f.settled_minor>0) AND c.settled_by IS NOT f.settled_by)
                UNION ALL
                SELECT 1 FROM v_fund_progress WHERE bill_id IS NOT NULL AND is_open=1
                    GROUP BY bill_id HAVING count(*)>1
                UNION ALL
                SELECT 1 FROM v_fund_progress f WHERE f.kind='refund' AND NOT EXISTS (
                    SELECT 1 FROM transactions t JOIN postings p ON p.transaction_id=t.id
                    WHERE t.id=f.expense_id AND t.kind='expense' AND t.business_day<=f.business_day
                    AND p.account_id=f.account_id AND p.amount_minor<=-f.amount_minor
                    AND (f.is_open=0 OR NOT EXISTS (SELECT 1 FROM transactions r
                        WHERE r.kind='reversal' AND r.related_id=t.id)))
                UNION ALL
                SELECT 1 FROM fund_events e JOIN fund_items f ON f.id=e.item_id
                WHERE e.business_day<f.business_day OR e.occurred_at NOT BETWEEN -62135596800 AND 253402300799
                    OR (e.action='settled' AND NOT EXISTS (
                        SELECT 1 FROM transactions t JOIN postings p ON p.transaction_id=t.id
                        WHERE t.id=e.transaction_id AND p.account_id=f.account_id
                        AND t.kind=CASE WHEN f.kind IN ('income','refund') THEN f.kind ELSE 'expense' END
                        AND p.amount_minor=CASE WHEN t.kind='expense' THEN -e.amount_minor ELSE e.amount_minor END
                        AND (f.kind<>'refund' OR t.related_id=f.expense_id)))
                UNION ALL
                SELECT 1 FROM deposits d WHERE NOT EXISTS (
                    SELECT 1 FROM transactions t JOIN operations o ON o.id=t.operation_id
                    JOIN postings p ON p.transaction_id=t.id JOIN postings s ON s.transaction_id=t.id
                    WHERE t.id=d.id AND t.kind='transfer' AND o.action='reconcile'
                    AND o.id=d.id AND o.actor='user' AND (SELECT count(*) FROM postings WHERE transaction_id=d.id)=2
                    AND p.account_id=d.account_id AND p.amount_minor=d.delta
                    AND s.account_id='system.suspense' AND s.amount_minor=-d.delta
                    AND d.reversed=EXISTS (SELECT 1 FROM transactions r WHERE r.kind='reversal' AND r.related_id=t.id))
                LIMIT 1
                """)
        guard invalid == nil else { throw BackupError.invalid }
    }

    private static func checkReconciliation(_ db: Database) throws {
        let invalid = try Row.fetchOne(
            db,
            sql: """
                SELECT 1 FROM v_balance_audit WHERE valid IS NOT 1
                UNION ALL
                SELECT 1 FROM balance_adjustments m LEFT JOIN v_balance_audit v ON m.id=v.adjustment_id
                WHERE v.check_id IS NULL
                UNION ALL
                SELECT 1 FROM transactions t JOIN operations o ON o.id=t.operation_id
                WHERE t.kind='adjustment' AND o.action='reconcile'
                  AND NOT EXISTS (SELECT 1 FROM balance_adjustments m WHERE m.id=t.id)
                LIMIT 1
                """)
        guard invalid == nil else { throw BackupError.invalid }
    }

    private static func checkSchema(_ db: Database, version: Int) throws {
        let migrator = try LedgerStore.migrator()
        let expected = try DatabaseQueue()
        defer { try? expected.close() }
        try migrator.migrate(expected, upTo: LedgerStore.migrations[version - 1])
        let query = """
            SELECT type, name, tbl_name, CAST(sql AS BLOB) AS definition
            FROM main.sqlite_schema ORDER BY type, name
            """
        var reference = try expected.read { try Row.fetchAll($0, sql: query) }
        guard let count = try Int.fetchOne(db, sql: "SELECT count(*) FROM main.sqlite_schema"),
            count <= reference.count
        else { throw BackupError.invalid }
        var actual = try Row.fetchAll(db, sql: query)
        // Early v2 prevented double allocation with a single partial index. Later migrations kept it.
        if version >= 2, let index = actual.firstIndex(where: { $0["name"] as String? == "one_expense_per_bill" }) {
            let row = actual.remove(at: index)
            let start = "CREATE UNIQUE INDEX one_expense_per_bill ON cash_commitments(settled_by)"
            let known = [
                start + "\n    WHERE direction = 'out' AND settled_by IS NOT NULL",
                start + " WHERE direction='out' AND settled_by IS NOT NULL",
            ]
            guard row["type"] as String? == "index", row["tbl_name"] as String? == "cash_commitments",
                let sql: Data = row["definition"], known.contains(where: { Data($0.utf8) == sql })
            else { throw BackupError.invalid }
            let replaced = ["bills_by_expense", "bill_link_insert", "bill_link_update"]
            reference.removeAll { replaced.contains($0["name"] as String) }
        }
        guard actual == reference,
            try migrator.appliedIdentifiers(db) == Set(LedgerStore.migrations.prefix(version))
        else { throw BackupError.invalid }
    }

    // Check the original operation, not today's category or current import owner. A later
    // user correction can legitimately detach an observation or replace a classification.
    private static func checkAgentReceipts(_ db: Database, version: Int) throws {
        let rules =
            version >= 8
            ? "UNION ALL SELECT request_id,'classify',source_id,transaction_id,NULL FROM agent_rule_receipts" : ""
        let invalid = try Row.fetchOne(
            db,
            sql: """
                WITH receipts AS (
                    SELECT request_id,kind,source_id,transaction_id,refund_id FROM agent_receipts
                    \(rules)
                )
                SELECT 1 FROM agent_receipts GROUP BY group_id
                HAVING count(*)<>min(item_count) OR count(*)<>max(item_count)
                    OR min(task_id)<>max(task_id) OR min(digest)<>max(digest)
                UNION ALL
                SELECT 1 FROM v_agent_receipt_audit a
                WHERE NOT EXISTS (SELECT 1 FROM v_agent_receipt_provenance p WHERE p.request_id=a.request_id)
                   OR NOT EXISTS (
                        SELECT 1 FROM change_log h WHERE h.operation_id=a.request_id
                          AND h.entity='agent_receipts' AND h.entity_id=a.request_id
                          AND h.field='proof' AND h.new_value=a.proof
                   )
                UNION ALL
                SELECT 1 FROM change_log h
                WHERE h.entity='agent_receipts' AND NOT EXISTS (
                    SELECT 1 FROM agent_receipts r WHERE r.request_id=h.operation_id AND r.request_id=h.entity_id
                )
                UNION ALL
                -- Native corrections need no marker. When present, an Agent marker must
                -- point to the exact receipt corrected by this operation.
                SELECT 1 FROM change_log h
                WHERE h.entity='agent_undo' AND NOT EXISTS (
                    SELECT 1 FROM operations u JOIN receipts r ON r.request_id=h.old_value
                    WHERE u.id=h.operation_id AND u.actor='user' AND u.grant_id IS NULL AND (
                        (r.kind='classify' AND u.action='undo' AND u.undo_of=r.request_id)
                        OR (r.kind='link' AND u.action='match' AND EXISTS (
                            SELECT 1 FROM source_links l WHERE l.operation_id=r.request_id
                              AND l.event_id=r.source_id AND l.transaction_id=r.transaction_id
                              AND l.created_entry=0 AND l.unlinked_by=u.id
                        ))
                        OR (r.kind='refund' AND u.action='undo' AND u.undo_of=r.refund_id AND EXISTS (
                            SELECT 1 FROM transactions t WHERE t.operation_id=u.id
                              AND t.kind='reversal' AND t.status='posted' AND t.related_id=r.refund_id
                        ))
                    )
                )
                LIMIT 1
                """)
        guard invalid == nil else { throw BackupError.invalid }
    }

    // Compare immutable before/after records to their original owners. A later
    // user change may legitimately move the live event or replace the category.
    private static func checkAgentRules(_ db: Database) throws {
        let invalid = try Row.fetchOne(
            db,
            sql: """
                WITH usage AS (
                    SELECT g.max_per_cycle_minor AS cap,
                        sum(r.amount_minor) OVER (
                            PARTITION BY v.rule_id,r.cycle_start ORDER BY v.revision
                        ) AS used,
                        o.created_at AS executed,
                        lag(o.created_at) OVER (PARTITION BY v.rule_id ORDER BY r.rowid) AS previous
                    FROM agent_rule_receipts r JOIN agent_rule_versions v ON v.grant_id=r.grant_id
                    JOIN grants g ON g.id=v.grant_id JOIN operations o ON o.id=r.request_id
                ), revocations AS (
                    SELECT h.entity_id AS grant_id, count(*) AS entries,
                        max(CASE WHEN h.old_value IS NULL AND o.actor='user' AND o.action='plan'
                            AND o.grant_id IS NULL AND o.id<>h.entity_id
                            AND h.new_value=CAST(o.created_at AS TEXT) THEN h.new_value END) AS revoked
                    FROM change_log h JOIN operations o ON o.id=h.operation_id
                    WHERE h.entity='grants' AND h.field='revoked_at'
                    GROUP BY h.entity_id
                )
                SELECT 1 FROM agent_rule_versions v JOIN grants g ON g.id=v.grant_id
                LEFT JOIN revocations x ON x.grant_id=g.id
                WHERE NOT EXISTS (
                    SELECT 1 FROM v_agent_rule_lineage l JOIN change_log h ON h.operation_id=l.grant_id
                    WHERE l.grant_id=v.grant_id AND h.entity='agent_rule_versions'
                      AND h.entity_id=l.grant_id AND h.field='proof' AND h.new_value=l.proof
                ) OR coalesce(x.entries,0)<>(g.revoked_at IS NOT NULL)
                  OR x.revoked IS NOT CAST(g.revoked_at AS TEXT)
                UNION ALL
                SELECT 1 FROM agent_rule_receipts r
                WHERE NOT EXISTS (SELECT 1 FROM v_agent_rule_provenance p WHERE p.request_id=r.request_id)
                   OR NOT EXISTS (
                       SELECT 1 FROM v_agent_rule_audit a JOIN change_log h ON h.operation_id=a.request_id
                       WHERE a.request_id=r.request_id AND h.entity='agent_rule_receipts'
                         AND h.entity_id=a.request_id AND h.field='proof' AND h.new_value=a.proof
                   )
                UNION ALL
                SELECT 1 FROM operations o JOIN agent_rule_versions v ON v.grant_id=o.grant_id
                WHERE NOT EXISTS (SELECT 1 FROM agent_rule_receipts r WHERE r.request_id=o.id)
                UNION ALL
                SELECT 1 FROM change_log h WHERE
                    (h.entity='agent_rule_receipts' AND NOT EXISTS (
                        SELECT 1 FROM agent_rule_receipts r WHERE r.request_id=h.operation_id AND r.request_id=h.entity_id
                    )) OR (h.entity='agent_rule_versions' AND NOT EXISTS (
                        SELECT 1 FROM agent_rule_versions v WHERE v.grant_id=h.operation_id AND v.grant_id=h.entity_id
                    ))
                UNION ALL
                -- Apply the active cap when each version ran. A later reduction
                -- must not invalidate last week's correctly authorized receipts.
                SELECT 1 FROM usage WHERE used>cap OR executed<previous
                LIMIT 1
                """)
        guard invalid == nil else { throw BackupError.invalid }
    }

    // The staged snapshot replays every goal to verify moved amounts. Also check all links
    // together since two valid goals could otherwise claim more than a single transfer.
    private static func checkSavings(_ db: Database) throws {
        let invalid = try Row.fetchOne(
            db,
            sql: """
                SELECT 1 FROM savings_goals g JOIN operations o ON o.id=g.id
                WHERE o.actor<>'user' OR o.action<>'plan'
                UNION ALL
                SELECT 1 FROM savings_events e
                JOIN operations o ON o.id=e.operation_id
                LEFT JOIN operations u ON u.undo_of=e.operation_id
                LEFT JOIN transactions j ON j.id=e.transaction_id
                JOIN accounts a ON a.id=e.account_id
                WHERE o.actor<>'user' OR o.action<>CASE e.kind
                        WHEN 'reserve' THEN 'reserve' WHEN 'withdraw' THEN 'release' ELSE 'plan' END
                    OR u.id IS NOT e.unlinked_by OR u.actor<>'user'
                    OR j.kind<>'transfer' OR j.business_day>e.business_day
                    OR a.is_spendable<>1 OR a.known_from IS NULL OR e.business_day<a.known_from
                    OR (e.unlinked_by IS NULL AND a.archived_at IS NOT NULL)
                UNION ALL
                SELECT 1 FROM savings_events e
                LEFT JOIN v_savings_transfers t ON t.transaction_id=e.transaction_id
                    AND t.account_id=e.account_id AND t.destination_id=e.destination_id
                WHERE e.transaction_id IS NOT NULL AND e.unlinked_by IS NULL
                GROUP BY e.transaction_id
                HAVING count(t.transaction_id)<>count(*) OR sum(e.amount_minor)>max(t.amount_minor)
                UNION ALL
                SELECT 1 FROM v_savings_positions p JOIN savings_goals g ON g.id=p.goal_id
                GROUP BY p.goal_id
                HAVING min(p.reserved_minor)<0 OR sum(p.reserved_minor)>g.target_minor
                LIMIT 1
                """)
        guard invalid == nil else { throw BackupError.invalid }
    }

    private static func checkWishLinks(_ db: Database) throws {
        let invalid = try Row.fetchOne(
            db,
            sql: """
                SELECT 1 FROM goals g
                WHERE g.cooling_until NOT BETWEEN 0 AND 253402300799
                   OR (g.status='achieved' AND g.revision>0 AND NOT EXISTS (
                        SELECT 1 FROM goal_purchases w WHERE w.goal_id=g.id AND w.unlinked_by IS NULL
                   ))
                UNION ALL
                SELECT 1 FROM goal_purchases w JOIN goals g ON g.id=w.goal_id
                JOIN transactions t ON t.id=w.transaction_id
                JOIN operations o ON o.id=w.operation_id
                WHERE t.kind<>'expense' OR o.actor<>'user'
                   OR (w.unlinked_by IS NULL AND (g.status<>'achieved'
                       OR EXISTS (SELECT 1 FROM cash_commitments b WHERE b.direction='out' AND b.settled_by=t.id)
                       OR EXISTS (SELECT 1 FROM transactions r WHERE r.kind='reversal' AND r.related_id=t.id)))
                   OR (w.unlinked_by IS NOT NULL AND (
                       w.released_minor IS NOT coalesce((
                           SELECT r.amount_minor FROM reserve_events r
                           WHERE r.operation_id=w.unlinked_by AND r.goal_id=g.id AND r.transaction_id=t.id
                       ),0)
                       OR w.converted_minor IS NOT coalesce((
                           SELECT -r.amount_minor FROM reserve_events r
                           WHERE r.operation_id=w.unlinked_by AND r.plan_id=t.id AND r.transaction_id=t.id
                       ),0)
                   ))
                   OR w.released_minor IS NOT coalesce((
                        SELECT -r.amount_minor FROM reserve_events r
                        WHERE r.operation_id=w.operation_id AND r.goal_id=g.id AND r.transaction_id=t.id
                   ),0)
                   OR w.converted_minor IS NOT coalesce((
                        SELECT r.amount_minor FROM reserve_events r
                        WHERE r.operation_id=w.operation_id AND r.plan_id=t.id AND r.transaction_id=t.id
                   ),0)
                LIMIT 1
                """)
        guard invalid == nil else { throw BackupError.invalid }
    }

    // Undo only owns expenses originally posted by that import. A detached observation may
    // legitimately belong to a later batch, so only active links require a current match.
    private static func checkImportLinks(_ db: Database) throws {
        let invalid = try Row.fetchOne(
            db,
            sql: """
                SELECT 1 FROM source_links l JOIN transactions t ON t.id=l.transaction_id
                JOIN import_batches b ON b.id=l.import_id JOIN source_events e ON e.id=l.event_id
                WHERE (l.created_entry=1 AND t.operation_id<>l.operation_id)
                   OR (l.unlinked_by IS NULL AND (e.import_id IS NOT l.import_id OR e.state<>'accepted'
                       OR b.undone_by IS NOT NULL OR EXISTS (
                           SELECT 1 FROM transactions r WHERE r.kind='reversal' AND r.related_id=t.id AND r.status='posted'
                       )))
                LIMIT 1
                """)
        guard invalid == nil else { throw BackupError.invalid }
    }

    private static func checkIncomePlans(_ db: Database) throws {
        do {
            try PlanningQueries.checkScheduleSize(db)
        } catch IncomePlanError.tooManyDates { throw BackupError.invalid }
        let invalid = try Row.fetchOne(
            db,
            sql: """
                SELECT 1 FROM income_plans p JOIN operations o ON p.id=o.id
                LEFT JOIN accounts a ON a.id=p.account_id
                WHERE o.actor<>'user' OR o.action<>'plan' OR (p.account_id IS NOT NULL AND a.is_spendable IS NOT 1)
                   OR NOT EXISTS (SELECT 1 FROM change_log c WHERE c.operation_id=p.id AND c.field='addIncome')
                UNION ALL
                SELECT 1 FROM income_occurrences i JOIN income_plans p ON p.id=i.plan_id
                JOIN operations o ON o.id=i.id LEFT JOIN operations u ON u.id=i.reopened_by
                LEFT JOIN transactions t ON t.id=i.transaction_id
                WHERE o.actor<>'user' OR o.action<>CASE WHEN i.id=i.transaction_id THEN 'record' ELSE 'plan' END
                   OR i.due_on<p.first_due_on OR (p.recurrence='once' AND i.due_on<>p.first_due_on)
                   OR (i.transaction_id IS NOT NULL AND (t.kind<>'income' OR (i.reopened_by IS NULL
                        AND NOT EXISTS (SELECT 1 FROM v_linkable_income v WHERE v.id=i.transaction_id))))
                   OR (i.reopened_by IS NOT NULL AND (u.actor<>'user' OR NOT (
                        (u.action='undo' AND u.undo_of IS i.transaction_id) OR (u.action='plan' AND EXISTS (
                            SELECT 1 FROM change_log c WHERE c.operation_id=u.id AND c.field='unlinkIncome')))))
                LIMIT 1
                """)
        guard invalid == nil else { throw BackupError.invalid }
    }

    // A few old monthly rows can expand into millions of generated bills in a tiny file.
    private static func checkScheduleSize(_ db: Database) throws {
        let budget = try Int.fetchOne(
            db,
            sql: """
                WITH series AS (
                    SELECT due_on, min(coalesce(stop_before,'9999-12-31'),date('now','+2 months')) AS last_day
                    FROM cash_commitments WHERE direction='out' AND monthly_day IS NOT NULL
                )
                SELECT coalesce(sum(max(1, 1 + (strftime('%Y',last_day)-strftime('%Y',due_on))*12
                    + strftime('%m',last_day)-strftime('%m',due_on))),0) FROM series
                """)
        guard let budget, budget <= 50_000 else { throw BackupError.invalid }
    }

    // SQL constraints protect new writes. Their trigger conditions don't run again on existing rows.
    private static func checkBalances(_ db: Database) throws {
        let issues = """
            SELECT 1 FROM transactions t LEFT JOIN postings p ON p.transaction_id=t.id
            GROUP BY t.id HAVING t.status<>'posted' OR count(DISTINCT p.account_id)<2 OR sum(p.amount_minor)<>0
            UNION ALL
            SELECT 1 FROM v_debt_coverage WHERE difference_minor IS NOT 0
            UNION ALL
            SELECT 1 FROM transactions WHERE occurred_at NOT BETWEEN -62135596800 AND 253402300799
            UNION ALL
            SELECT 1 FROM source_events WHERE occurred_at NOT BETWEEN -62135596800 AND 253402300799
            UNION ALL
            SELECT 1 FROM operations WHERE created_at NOT BETWEEN -62135596800 AND 253402300799
            UNION ALL
            SELECT 1 FROM transactions t JOIN operations o ON o.id=t.operation_id
            JOIN postings p ON p.transaction_id=t.id
            WHERE t.id=o.id AND o.actor='user' AND o.action='record'
              AND t.kind IN ('expense','income','transfer','repayment','refund')
            GROUP BY t.id HAVING count(*) FILTER (WHERE p.amount_minor<0)<>1
                OR (t.kind<>'repayment' AND count(*)<>2)
            UNION ALL
            SELECT 1 FROM v_installment_balances
            WHERE principal_minor<0 OR interest_minor<0 OR fee_minor<0
               OR typeof(principal_minor)<>'integer' OR typeof(interest_minor)<>'integer' OR typeof(fee_minor)<>'integer'
            UNION ALL
            SELECT 1 FROM v_reserves r LEFT JOIN goals g ON g.id=r.goal_id
            WHERE r.reserved_minor<0 OR (r.purpose='goal' AND (r.reserved_minor>g.target_minor OR
                    (r.reserved_minor>0 AND g.status NOT IN ('saving','paused'))))
                OR (r.purpose='debt' AND r.reserved_minor>COALESCE((
                    SELECT sum(principal_minor+interest_minor+fee_minor) FROM v_installment_balances
                    WHERE plan_id=r.plan_id AND direction='out'),0))
            UNION ALL
            SELECT 1 FROM transactions t JOIN transactions original ON original.id=t.related_id
            WHERE t.kind='reversal' AND (original.kind='reversal' OR
                (SELECT count(*) FROM postings WHERE transaction_id=t.id)
                <> (SELECT count(*) FROM postings WHERE transaction_id=original.id))
            UNION ALL
            SELECT 1 FROM transactions t JOIN postings p ON t.id=p.transaction_id
            JOIN transactions original ON original.id=t.related_id JOIN accounts a ON a.id=p.account_id
            LEFT JOIN postings o ON o.id=p.reverses_id
            WHERE t.kind='reversal' AND (o.transaction_id IS NOT t.related_id OR p.amount_minor IS NOT -o.amount_minor
                OR (a.kind NOT IN ('income','expense','equity','suspense') AND
                    (original.business_day>=a.known_from) IS NOT (t.business_day>=a.known_from))
                OR p.account_id IS NOT o.account_id OR p.installment_id IS NOT o.installment_id OR p.component IS NOT o.component)
            LIMIT 1
            """
        guard try Row.fetchOne(db, sql: issues) == nil else { throw BackupError.invalid }
    }
}
