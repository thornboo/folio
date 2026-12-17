import Foundation
import GRDB
import Testing

@testable import folio

/// Exercise the migration directly so a regression in a database guard cannot
/// hide behind the native writer's preflight checks.
struct RuleSchemaTests {
    private static let accounts = """
        INSERT INTO accounts(id,name,kind,known_from,is_spendable) VALUES
            ('bank','工资卡','bank','2024-01-01',1),('debit','备用卡','bank','2024-01-01',1),
            ('food','消费','expense',NULL,0);
        INSERT INTO categories(id,name,kind) VALUES ('meal','餐饮','expense'),('other','其他','expense');
        INSERT INTO categories(id,name,kind,parent_id) VALUES ('c','饮品','expense','meal');
        """

    private static let grant = """
        INSERT INTO operations(id,actor,action,created_at) VALUES ('g','user','plan',1704067200);
        INSERT INTO grants(id,action,account_id,max_per_action_minor,max_per_cycle_minor,granted_at)
            VALUES ('g','classify','bank',3000,3000,1704067200);
        INSERT INTO agent_rule_versions(grant_id,rule_id,revision,binding,account_id,provider,scope,
            merchant,category_id,zone,expires_at)
            VALUES ('g','drinks',1,'local','bank','wechat','home','咖啡','c','+08:00',1709424000);
        """

    private static let purchase = purchaseSQL(legacy: false)

    private static func purchaseSQL(legacy: Bool) -> String {
        """
        INSERT INTO operations(id,actor,action,created_at) VALUES
            ('batch','user','import',1704067300),('coffee','user','record',1704067300);
        INSERT INTO import_batches(id,operation_id,provider,payload_hash) VALUES ('batch','batch','wechat','hash');
        INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at)
            VALUES ('coffee','coffee','expense','2024-01-01',1704067250);
        INSERT INTO postings(id,transaction_id,account_id,amount_minor) VALUES
            ('paid','coffee','bank',-1680),('item','coffee','food',1680);
        UPDATE transactions SET status='posted' WHERE id='coffee';
        INSERT INTO source_events(id,provider,source_scope,event_type,external_id,received_at,occurred_at,
            amount_minor,direction,account_id,merchant_hint,state,import_id\(legacy ? "" : ",identified_merchant"))
            VALUES ('source','wechat','home','payment','order',1704067300,1704067250,
                    1680,'out','bank','咖啡','accepted','batch'\(legacy ? "" : ",1"));
        INSERT INTO source_links(id,event_id,transaction_id,operation_id,import_id,created_entry)
            VALUES ('origin','source','coffee','coffee','batch',1);
        INSERT INTO batch_events(batch_id,event_id,disposition) VALUES ('batch','source','added');
        """
    }

    private static let effect = """
        INSERT INTO operations(id,actor,action,created_at,grant_id)
            VALUES ('auto','agent','classify',1704067310,'g');
        INSERT INTO posting_details(posting_id,category_id,manually_locked,operation_id)
            VALUES ('item','c',0,'auto');
        INSERT INTO change_log(operation_id,entity,entity_id,field,old_value,new_value) VALUES
            ('auto','posting_details','item','category_id',NULL,'c'),
            ('auto','posting_details','item','operation_id',NULL,'auto'),
            ('auto','posting_details','item','manually_locked',NULL,'0'),
            ('auto','posting_details','item','project_id',NULL,NULL),
            ('auto','posting_details','item','existed','0','1');
        """

    private static let receipt = """
        INSERT INTO agent_rule_receipts(request_id,grant_id,transaction_id,source_id,posting_id,
            category_id,cycle_start,amount_minor,source_snapshot)
            VALUES ('auto','g','coffee','source','item','c','2024-01-01',1680,zeroblob(32));
        """

    private static let first = accounts + grant + purchase + effect + receipt

    private static let reissue = """
        INSERT INTO operations(id,actor,action,created_at) VALUES ('next','user','plan',1704067400);
        UPDATE grants SET revoked_at=1704067400 WHERE id='g';
        INSERT INTO change_log(operation_id,entity,entity_id,field,new_value)
            VALUES ('next','grants','g','revoked_at','1704067400');
        INSERT INTO grants(id,action,account_id,max_per_action_minor,max_per_cycle_minor,granted_at)
            VALUES ('next','classify','bank',3000,3000,1704067400);
        INSERT INTO agent_rule_versions(grant_id,rule_id,revision,binding,account_id,provider,scope,
            merchant,category_id,zone,expires_at)
            VALUES ('next','drinks',2,'replacement','bank','wechat','home','咖啡','c','+08:00',1709424000);
        """

    private static func second(_ sql: String, amount: Int) -> String {
        var value = sql.replacingOccurrences(of: "1680", with: String(amount))
            .replacingOccurrences(of: "1704067", with: "1704068")
            .replacingOccurrences(of: "'g'", with: "'next'")
        for id in ["coffee", "paid", "item", "batch", "source", "origin", "order", "auto"] {
            value = value.replacingOccurrences(of: "'\(id)'", with: "'\(id)2'")
        }
        return value
    }

    @Test func upgradePreservesSevenAndRejectsAMissingGuard() async throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let old = try DatabaseQueue(path: file.path)
        try LedgerStore.migrator().migrate(old, upTo: "007_agent_receipts")
        try await old.write { try $0.execute(sql: Self.accounts + Self.purchaseSQL(legacy: true)) }
        try old.close()
        #expect(try BackupValidation.inspect(file) == 7)
        let upgraded = try await LedgerStore.open(at: file)
        let snapshot = try await upgraded.snapshot()
        #expect(snapshot.entries.first?.amountFen == 1680)
        let original = try #require(snapshot.entries.first)
        #expect(RuleSource.observed(original, in: snapshot.imports) == nil)
        let grants = try await upgraded.queue.read {
            try Int.fetchOne($0, sql: "SELECT count(*) FROM agent_rule_versions")
        }
        #expect(grants == 0)
        #expect(try BackupValidation.inspect(file) == LedgerStore.migrations.count)
        try await upgraded.queue.write { try $0.execute(sql: "DROP TRIGGER agent_rule_receipt_guard") }
        try await upgraded.close()
        await #expect(throws: LedgerStore.OpenError.self) { try await LedgerStore.open(at: file) }
    }

    @Test func onlyExplicitSequentialGrantsCanAuthorizeAClassification() throws {
        for (original, replacement) in [
            ("'user','plan'", "'system','plan'"), ("3000,3000", "3001,3000"),
            ("'drinks',1", "'drinks',2"), ("'+08:00'", "'+09:00'"), ("1709424000", "1704067200"),
        ] {
            let db = try TestDatabase()
            try db.execute(Self.accounts)
            #expect(throws: TestDatabase.Failure.self) {
                try db.execute(Self.grant.replacingOccurrences(of: original, with: replacement))
            }
        }
        for (original, replacement) in [
            ("'drinks',2", "'renamed',1"), ("'home'", "'office'"), ("'drinks',2", "'drinks',3"),
            ("UPDATE grants SET revoked_at=1704067400 WHERE id='g';", ""),
        ] {
            let db = try TestDatabase()
            try db.execute(Self.first)
            #expect(throws: TestDatabase.Failure.self) {
                try db.execute(Self.reissue.replacingOccurrences(of: original, with: replacement))
            }
        }
    }

    @Test func receiptRequiresTheOriginalUnlockedExpenseWithinItsApprovedScope() throws {
        for (original, replacement) in [
            ("'咖啡'", "'咖啡分店'"), ("'home'", "'work'"), ("'out','bank'", "'out','debit'"),
            ("'paid','coffee','bank'", "'paid','coffee','debit'"), ("'payment'", "'refund'"),
            ("'order'", "NULL"), ("1704067250", "1704067200"), ("1704067300", "1704067200"),
            ("'accepted','batch',1", "'accepted','batch',0"),
            ("'coffee','batch',1", "'coffee','batch',0"), ("'manually_locked',NULL", "'manually_locked','1'"),
            ("'category_id',NULL", "'category_id','other'"), ("'item','c',0", "'item','c',1"),
            ("1704067310", "1709424000"),
        ] {
            let db = try TestDatabase()
            let rows = (Self.purchase + Self.effect).replacingOccurrences(of: original, with: replacement)
            try db.execute(Self.accounts + Self.grant + rows)
            #expect(throws: TestDatabase.Failure.self) { try db.execute(Self.receipt) }
        }
    }

    @Test func aNewAutomaticOperationCannotOverwriteAnActualLockOrCategory() throws {
        for (category, locked) in [("NULL", 1), ("'other'", 0)] {
            let db = try TestDatabase()
            try db.execute(Self.accounts + Self.grant + Self.purchase)
            try db.execute(
                """
                INSERT INTO posting_details(posting_id,category_id,manually_locked,operation_id)
                    VALUES ('item',\(category),\(locked),'coffee');
                INSERT INTO operations(id,actor,action,created_at,grant_id)
                    VALUES ('auto','agent','classify',1704067310,'g');
                """)
            #expect(throws: TestDatabase.Failure.self) {
                try db.execute("UPDATE posting_details SET category_id='c',manually_locked=0,operation_id='auto'")
            }
            #expect(throws: TestDatabase.Failure.self) {
                try db.execute(
                    """
                    INSERT OR REPLACE INTO posting_details(posting_id,category_id,manually_locked,operation_id)
                        VALUES ('item','c',0,'auto')
                    """)
            }
            #expect(try db.text("SELECT operation_id FROM posting_details") == "coffee")
        }
    }

    @Test func quotaSurvivesRevisionAndTheHistoryCannotBeReplaced() throws {
        let db = try TestDatabase()
        try db.execute(Self.first)
        for invalid in [
            "UPDATE agent_rule_versions SET scope='work'", "DELETE FROM agent_rule_versions",
            "UPDATE agent_rule_receipts SET amount_minor=1", "DELETE FROM agent_rule_receipts",
            "UPDATE grants SET revoked_at=1704067309", "UPDATE source_events SET identified_merchant=0",
            Self.receipt.replacingOccurrences(of: "INSERT INTO", with: "INSERT OR REPLACE INTO"),
        ] {
            #expect(throws: TestDatabase.Failure.self) { try db.execute(invalid) }
        }
        try db.execute(Self.reissue)
        try db.execute("SAVEPOINT retry;" + Self.second(Self.purchase + Self.effect, amount: 1321))
        #expect(throws: TestDatabase.Failure.self) { try db.execute(Self.second(Self.receipt, amount: 1321)) }
        try db.execute("ROLLBACK TO retry; RELEASE retry;")
        try db.execute(Self.second(Self.purchase + Self.effect + Self.receipt, amount: 1320))
        #expect(try db.integer("SELECT sum(amount_minor) FROM agent_rule_receipts") == 3000)
    }

    @Test func backupsAllowSubsequentCorrectionsButRejectChangedProofs() async throws {
        try await AgentTestLedger.withLedger { store, file in
            try await store.queue.write { db in
                try db.execute(sql: Self.first + Self.reissue)
                try db.execute(sql: Self.second(Self.purchase + Self.effect + Self.receipt, amount: 1320))
                try db.execute(
                    sql: """
                        INSERT INTO operations(id,actor,action,created_at,undo_of) VALUES
                            ('fix','user','undo',1704069100,'auto'),('retire','user','undo',1704069200,'batch');
                        DELETE FROM posting_details WHERE posting_id='item';
                        INSERT INTO change_log(operation_id,entity,entity_id,field,old_value,new_value)
                            VALUES ('fix','agent_undo','group','task','auto','digest');
                        UPDATE source_links SET unlinked_by='retire' WHERE id='origin';
                        UPDATE import_batches SET undone_by='retire' WHERE id='batch';
                        UPDATE source_events SET import_id='batch2',account_id='debit',state='pending'
                            WHERE id='source';
                        UPDATE categories SET archived_at=1704069201 WHERE id='meal';
                        """)
            }
            #expect(try BackupValidation.inspect(file) == LedgerStore.migrations.count)
            try await store.queue.write { db in
                let stored = try String.fetchOne(
                    db, sql: "SELECT sql FROM sqlite_schema WHERE name='agent_rule_receipt_no_update'")
                let sql = try #require(stored)
                try db.execute(sql: "DROP TRIGGER agent_rule_receipt_no_update")
                try db.execute(sql: "UPDATE agent_rule_receipts SET source_snapshot=randomblob(32)")
                try db.execute(sql: sql)
            }
            #expect(throws: BackupError.invalid) { try BackupValidation.inspect(file) }
        }
    }

    @Test func backupReplaysPriorUsageEvenIfTheLiveGuardWasBypassed() async throws {
        try await AgentTestLedger.withLedger { store, file in
            try await store.queue.write { db in
                try db.execute(sql: Self.first + Self.reissue)
                let stored = try String.fetchOne(
                    db, sql: "SELECT sql FROM sqlite_schema WHERE name='agent_rule_receipt_guard'")
                let sql = try #require(stored)
                try db.execute(sql: "DROP TRIGGER agent_rule_receipt_guard")
                try db.execute(sql: Self.second(Self.purchase + Self.effect + Self.receipt, amount: 1321))
                try db.execute(
                    sql: """
                        INSERT INTO change_log(operation_id,entity,entity_id,field,new_value)
                        SELECT request_id,'agent_rule_receipts',request_id,'proof',proof
                        FROM v_agent_rule_audit WHERE request_id='auto2'
                        """)
                try db.execute(sql: sql)
            }
            #expect(throws: BackupError.invalid) { try BackupValidation.inspect(file) }
        }
    }
}
