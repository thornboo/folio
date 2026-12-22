import Foundation
import GRDB

/// One queue per ledger. The application owns the lifetime of the live store.
struct LedgerStore: Sendable {
    enum OpenError: Error {
        case missingMigration, unsupportedVersion, unrecognizedDatabase
    }

    let queue: DatabaseQueue

    static func isDamaged(_ error: Error) -> Bool {
        guard let failure = error as? DatabaseError else { return false }
        return failure.resultCode == .SQLITE_CORRUPT || failure.resultCode == .SQLITE_NOTADB
    }

    static func open(at file: URL) async throws -> LedgerStore {
        // This nonisolated async entry point keeps file I/O and migrations off the main actor.
        try LedgerStore(file: file)
    }

    static let migrations = [
        "001_initial", "002_planning", "003_imports", "004_order_revisions", "005_wishlist", "006_savings",
        "007_agent_receipts", "008_agent_rules", "009_opening_time", "010_credit_refunds", "011_balance_checks",
        "012_fund_items", "013_financing", "014_income_plans",
        "015_budgets", "016_subscriptions", "017_expense_shares", "018_batch_corrections",
        "019_expense_refunds",
        "020_legacy_migration",
    ]

    private static func migrationSQL(_ name: String) throws -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: "sql") else {
            throw OpenError.missingMigration
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    static func migrator() throws -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        for name in migrations {
            let sql = try migrationSQL(name)
            migrator.registerMigration(name, foreignKeyChecks: .immediate) { db in
                try db.execute(sql: sql)
            }
        }
        return migrator
    }

    /// GRDB normally commits each version separately. For an existing ledger, keep all
    /// pending scripts and their receipts in one transaction, including final validation.
    static func upgrade(_ queue: DatabaseQueue, from version: Int) throws {
        guard version > 0, version < migrations.count else { throw OpenError.unsupportedVersion }
        try queue.write { db in
            try validateUpgrade(db, version: version)
            for index in version..<migrations.count {
                try Task.checkCancellation()
                let name = migrations[index]
                try db.execute(sql: migrationSQL(name))
                guard try Int.fetchOne(db, sql: "PRAGMA user_version") == index + 1 else {
                    throw OpenError.unrecognizedDatabase
                }
                // Mirror GRDB 7's migration receipt. Both the table definition and the
                // identifiers are checked against DatabaseMigrator before committing.
                try db.execute(sql: "INSERT INTO grdb_migrations(identifier) VALUES (?)", arguments: [name])
            }
            try validateUpgrade(db, version: migrations.count)
            try Task.checkCancellation()
        }
    }

    private static func validateUpgrade(_ db: Database, version: Int) throws {
        do {
            guard try Int.fetchOne(db, sql: "PRAGMA user_version") == version else {
                throw OpenError.unrecognizedDatabase
            }
            try BackupValidation.checkSchema(db, version: version)
            guard try String.fetchAll(db, sql: "PRAGMA integrity_check(1)") == ["ok"],
                try Row.fetchOne(db, sql: "PRAGMA foreign_key_check") == nil
            else { throw OpenError.unrecognizedDatabase }
        } catch BackupError.invalid {
            throw OpenError.unrecognizedDatabase
        }
    }

    private init(file: URL) throws {
        let directory = file.deletingLastPathComponent()
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: protection)

        var config = Configuration()
        config.foreignKeysEnabled = true
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA recursive_triggers = ON")
        }
        let queue = try DatabaseQueue(path: file.path, configuration: config)
        let migrator = try Self.migrator()
        let identifiers = Self.migrations
        let version = try queue.read { db in
            let version = try Int.fetchOne(db, sql: "PRAGMA user_version")
            guard let version, (0...identifiers.count).contains(version), try !migrator.hasBeenSuperseded(db) else {
                throw OpenError.unsupportedVersion
            }
            guard try migrator.appliedMigrations(db) == Array(identifiers.prefix(version)) else {
                throw OpenError.unrecognizedDatabase
            }
            if version > 0 {
                var required: Set<String> = [
                    "accounts", "transactions", "postings", "operations", "categories", "posting_details", "change_log",
                    "v_posted_lines", "v_account_balances", "v_available_cash", "one_reversal",
                    "validate_journal", "journal_start_draft", "posted_header_update", "posted_header_delete",
                    "line_insert_guard", "line_update_guard", "line_delete_guard",
                    "credit_profiles", "credit_statements", "debt_plans", "installments",
                    "v_installment_balances", "v_debt_coverage", "prevent_overpayment",
                    "installment_update_guard", "installment_insert_guard", "retain_settled_period",
                    "cash_commitments", "planning_preferences", "reserve_events", "v_reserves",
                    "reserve_guard", "reserve_no_update", "reserve_no_delete",
                    "source_events", "source_links", "import_batches", "batch_events", "source_identity",
                    "event_active_link", "link_source", "unlink_source", "protect_source", "retain_source_link",
                    "retain_evidence",
                ]
                if version >= 20 {
                    required.formUnion([
                        "legacy_batches", "legacy_rows", "legacy_balances", "legacy_batch_guard", "legacy_row_guard",
                        "legacy_batch_immutable", "legacy_batch_retain", "legacy_row_immutable", "legacy_row_retain",
                        "legacy_balance_immutable", "legacy_balance_retain",
                    ])
                }
                if version >= 19 {
                    required.formUnion([
                        "expense_refund_parts", "refund_part_guard", "retain_refund_part", "immutable_refund_part",
                        "v_initial_expense_refunds", "v_expense_recovery_candidates",
                    ])
                }
                if version >= 18 {
                    required.formUnion([
                        "batch_corrections", "batch_correction_items", "v_batch_merchants", "batch_correction_guard",
                        "correction_item_guard", "batch_correction_immutable", "batch_correction_retain",
                        "correction_item_immutable", "correction_item_retain",
                    ])
                }
                if version >= 17 {
                    required.formUnion([
                        "expense_splits", "expense_parts", "expense_recoveries", "expense_groups",
                        "expense_group_items",
                        "one_expense_split", "one_expense_recovery", "v_expense_recoveries", "v_expense_groups",
                        "expense_split_guard", "expense_split_retire", "expense_part_history", "expense_recovery_guard",
                        "expense_recovery_history", "recovery_income_guard", "recovery_fund_guard",
                        "expense_group_guard",
                        "parties", "party_aliases",
                    ])
                }
                if version >= 16 {
                    required.formUnion([
                        "subscriptions", "subscription_insert_guard", "subscription_update_guard",
                        "subscription_retain",
                    ])
                }
                if version >= 15 {
                    required.formUnion([
                        "budgets", "projects", "budget_period_limits", "budgets_by_scope",
                        "budget_scope_guard", "budget_limit_guard",
                    ])
                    _ = try db.makeStatement(sql: "SELECT cycle,payday_day,revision,archived_at FROM budgets")
                }
                if version >= 14 {
                    required.formUnion([
                        "income_plans", "income_occurrences", "one_income_occurrence", "one_income_receipt",
                        "v_linkable_income", "income_occurrence_guard", "income_occurrence_history",
                        "income_occurrence_retain",
                    ])
                    _ = try db.makeStatement(sql: "SELECT repeat_unit FROM cash_commitments")
                }
                if version >= 13 {
                    required.formUnion([
                        "financing_contracts", "financing_sources", "financing_payments", "v_financed_sources",
                        "v_financing_movements", "financing_source_guard", "one_financing_per_source",
                        "financing_returns", "v_financing_returns", "financing_waivers",
                    ])
                    _ = try db.makeStatement(sql: "SELECT financed_minor FROM v_payable_installments")
                }
                if version >= 12 {
                    required.formUnion([
                        "fund_items", "fund_events", "v_fund_progress", "v_fund_events", "fund_by_purchase",
                        "fund_by_bill", "fund_by_reference", "fund_event_history", "fund_transition",
                        "fund_event_guard",
                        "fund_item_no_update", "fund_item_no_delete", "fund_event_no_update", "fund_event_no_delete",
                    ])
                    _ = try db.makeStatement(sql: "SELECT settled_minor,is_open,settled_by FROM v_fund_progress")
                }
                if version >= 11 {
                    required.formUnion([
                        "balance_checks", "balance_adjustments", "balance_by_account", "v_credit_offsets",
                        "balance_check_guard", "balance_adjustment_guard", "balance_post_guard",
                        "balance_check_no_update", "balance_check_no_delete", "balance_link_no_update",
                        "balance_link_no_delete", "balance_reversal_guard", "v_balance_audit",
                    ])
                    _ = try db.makeStatement(sql: "SELECT check_id FROM v_balance_audit")
                }
                if version >= 10 {
                    required.formUnion(["credit_refund_guard", "v_credit_returns", "v_payable_installments"])
                    _ = try db.makeStatement(sql: "SELECT issued_minor FROM installments")
                    _ = try db.makeStatement(sql: "SELECT net_minor FROM v_payable_installments")
                }
                if version >= 9 {
                    _ = try db.makeStatement(sql: "SELECT opening_through FROM accounts")
                }
                if version >= 8 {
                    required.formUnion([
                        "grants", "operation_grant_guard", "grant_only_revoke", "grant_no_delete",
                        "operations_no_update", "operations_no_delete", "change_log_no_update", "change_log_no_delete",
                        "agent_rule_versions", "agent_rule_receipts", "agent_rule_quota", "retain_merchant_identity",
                        "v_agent_rule_lineage", "v_agent_rule_provenance", "v_agent_rule_audit",
                        "agent_rule_guard", "agent_rule_revoke_guard", "agent_rule_no_update", "agent_rule_no_delete",
                        "agent_rule_preserve_insert", "agent_rule_preserve_update",
                        "agent_rule_receipt_guard", "agent_rule_receipt_no_update", "agent_rule_receipt_no_delete",
                    ])
                    _ = try db.makeStatement(sql: "SELECT grant_id,proof FROM v_agent_rule_lineage")
                    _ = try db.makeStatement(sql: "SELECT request_id FROM v_agent_rule_provenance")
                    _ = try db.makeStatement(sql: "SELECT request_id,proof FROM v_agent_rule_audit")
                }
                if version >= 7 {
                    required.formUnion([
                        "agent_receipts", "agent_by_task", "agent_by_expense", "agent_receipt_guard",
                        "agent_receipt_no_update", "agent_receipt_no_delete",
                        "v_agent_receipt_provenance", "v_agent_receipt_audit",
                    ])
                    _ = try db.makeStatement(sql: "SELECT request_id,proof FROM v_agent_receipt_audit")
                    _ = try db.makeStatement(sql: "SELECT request_id FROM v_agent_receipt_provenance")
                }
                if version >= 6 {
                    required.formUnion([
                        "savings_goals", "savings_events", "savings_by_transfer", "savings_by_goal",
                        "v_savings_positions", "v_savings_transfers", "check_savings_event", "close_savings_event",
                        "check_savings_undo", "retain_savings_event", "savings_target_guard",
                        "protect_savings_transfer",
                    ])
                    _ = try db.makeStatement(
                        sql: "SELECT monthly_minor,income_percent,paused,revision FROM savings_goals")
                    _ = try db.makeStatement(sql: "SELECT reserved_minor FROM v_savings_positions")
                }
                if version >= 5 {
                    required.formUnion([
                        "goals", "goal_purchases", "active_goal_purchase", "one_wish_per_expense",
                        "check_goal_purchase", "close_goal_purchase", "retain_goal_purchase",
                        "bill_excludes_wish_insert", "bill_excludes_wish_update", "retain_goal", "goal_target_guard",
                    ])
                    _ = try db.makeStatement(sql: "SELECT note,revision FROM goals")
                }
                if version >= 4 {
                    required.insert("one_accepted_order")
                    _ = try db.makeStatement(sql: "SELECT revision_of FROM source_events")
                }
                if version >= 3 {
                    required.formUnion([
                        "events_by_import", "links_by_import", "one_import_owner", "check_import_link",
                        "preserve_import_link",
                    ])
                    _ = try db.makeStatement(
                        sql: "SELECT import_id,method_hint,category_hint,review_reason,date_only FROM source_events")
                    _ = try db.makeStatement(sql: "SELECT import_id,created_entry FROM source_links")
                    _ = try db.makeStatement(
                        sql: "SELECT payload_hash,duplicate_count,skipped_count,retained_count FROM import_batches")
                }
                if version >= 2 {
                    required.insert("one_monthly_occurrence")
                    // Earlier v2 builds guarded new links with a unique partial index.
                    let unique = try Bool.fetchOne(
                        db,
                        sql: """
                            SELECT EXISTS (SELECT 1 FROM pragma_index_list('cash_commitments')
                                WHERE name='one_expense_per_bill' AND "unique"=1)
                            """)
                    if unique != true {
                        required.formUnion(["bills_by_expense", "bill_link_insert", "bill_link_update"])
                    }
                    _ = try db.makeStatement(sql: "SELECT payday_day,reserve_future_credit FROM planning_preferences")
                    _ = try db.makeStatement(sql: "SELECT monthly_day,series_id,stop_before FROM cash_commitments")
                }
                let objects = try String.fetchSet(db, sql: "SELECT name FROM sqlite_schema")
                guard required.isSubset(of: objects) else {
                    throw OpenError.unrecognizedDatabase
                }
            } else {
                let existing = try Int.fetchOne(
                    db,
                    sql: """
                        SELECT count(*) FROM sqlite_schema
                        WHERE name NOT LIKE 'sqlite_%' AND name <> 'grdb_migrations'
                        """)
                guard existing == 0 else { throw OpenError.unrecognizedDatabase }
            }
            return version
        }
        try FileManager.default.setAttributes(protection, ofItemAtPath: file.path)
        if version == 0 {
            try migrator.migrate(queue)
        } else if version < identifiers.count {
            try Self.upgrade(queue, from: version)
        }
        self.queue = queue
    }

    func close() async throws {
        try queue.close()
    }
}
