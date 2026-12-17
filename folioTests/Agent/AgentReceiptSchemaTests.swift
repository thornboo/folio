import Foundation
import GRDB
import Testing

@testable import folio

struct AgentReceiptSchemaTests {
    private static let expense = """
        INSERT INTO accounts(id,name,kind,known_from,is_spendable) VALUES
            ('bank','工资卡','bank','2025-01-01',1),('food','消费','expense',NULL,0);
        INSERT INTO operations(id,actor,action,created_at) VALUES ('lunch','user','record',1);
        INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at)
            VALUES ('lunch','lunch','expense','2025-01-02',1);
        INSERT INTO postings(id,transaction_id,account_id,amount_minor) VALUES
            ('paid','lunch','bank',-2850),('meal','lunch','food',2850);
        UPDATE transactions SET status='posted' WHERE id='lunch';
        """

    private static let classification = """
        INSERT INTO categories(id,name,kind) VALUES ('c','餐饮','expense');
        INSERT INTO operations(id,actor,action,created_at) VALUES ('label','user','classify',2);
        INSERT INTO posting_details(posting_id,category_id,manually_locked,operation_id)
            VALUES ('meal','c',1,'label');
        INSERT INTO change_log(operation_id,entity,entity_id,field,old_value,new_value) VALUES
            ('label','posting_details','meal','category_id',NULL,'c'),
            ('label','posting_details','meal','operation_id',NULL,'label'),
            ('label','posting_details','meal','manually_locked',NULL,'1'),
            ('label','posting_details','meal','project_id',NULL,NULL),
            ('label','posting_details','meal','existed','0','1');
        """

    private static let receipt = """
        INSERT INTO agent_receipts(request_id,task_id,group_id,item_index,item_count,digest,source_snapshot,
            kind,transaction_id,posting_id,category_id,amount_minor)
        VALUES ('label','task','group',0,1,zeroblob(32),zeroblob(32),'classify','lunch','meal','c',2850);
        """

    @Test func upgradingSixKeepsTransactionsAndRequiresTheNewGuardsOnReopen() async throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let old = try DatabaseQueue(path: file.path)
        try LedgerStore.migrator().migrate(old, upTo: "006_savings")
        try await old.write { try $0.execute(sql: Self.expense) }
        try old.close()
        #expect(try BackupValidation.inspect(file) == 6)

        let upgraded = try await LedgerStore.open(at: file)
        let entries = try await upgraded.snapshot().entries
        #expect(entries.count == 1 && entries.first?.id == "lunch" && entries.first?.amountFen == 2850)
        let count = try await upgraded.queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM agent_receipts") }
        #expect(count == 0)
        #expect(try BackupValidation.inspect(file) == LedgerStore.migrations.count)
        try await upgraded.queue.write { try $0.execute(sql: "DROP TRIGGER agent_receipt_guard") }
        try await upgraded.close()
        await #expect(throws: LedgerStore.OpenError.self) { try await LedgerStore.open(at: file) }
    }

    @Test func receiptRequiresTheActualHumanCommandAndItsCompleteChangeLog() throws {
        for invalid in [
            Self.classification.replacingOccurrences(of: "'user'", with: "'system'"),
            Self.classification.replacingOccurrences(of: "'project_id'", with: "'unknown'"),
            Self.classification.replacingOccurrences(of: "'manually_locked',NULL", with: "'manually_locked','1'"),
            Self.classification + "UPDATE categories SET archived_at=3;",
        ] {
            let db = try TestDatabase()
            try db.execute(Self.expense + invalid)
            #expect(throws: TestDatabase.Failure.self) { try db.execute(Self.receipt) }
            #expect(try db.integer("SELECT count(*) FROM agent_receipts") == 0)
        }
    }

    @Test func mismatchedEffectsAndReceiptReplacementAreBlocked() throws {
        let db = try TestDatabase()
        try db.execute(Self.expense + Self.classification)
        for invalid in [
            Self.receipt.replacingOccurrences(of: "2850", with: "2851"),
            Self.receipt.replacingOccurrences(of: "'meal'", with: "'paid'"),
            Self.receipt.replacingOccurrences(of: "zeroblob(32)", with: "zeroblob(31)"),
            Self.receipt.replacingOccurrences(of: "'group',0,1", with: "'group',1,1"),
            Self.receipt.replacingOccurrences(of: "'group',0,1", with: "'group',0,21"),
        ] {
            #expect(throws: TestDatabase.Failure.self) { try db.execute(invalid) }
        }
        try db.execute(Self.receipt)
        #expect(try db.integer("SELECT count(*) FROM change_log WHERE entity='agent_receipts'") == 1)
        for invalid in [
            "UPDATE agent_receipts SET amount_minor=1", "DELETE FROM agent_receipts",
            Self.receipt.replacingOccurrences(of: "INSERT INTO", with: "INSERT OR REPLACE INTO"),
        ] {
            #expect(throws: TestDatabase.Failure.self) { try db.execute(invalid) }
        }
    }

    @Test func backupAllowsLaterManualEditsButRejectsAChangedReceiptWithTheCorrectSchema() async throws {
        try await AgentTestLedger.withLedger { store, file in
            try await store.queue.write { db in
                try db.execute(sql: Self.expense + Self.classification + Self.receipt)
                try db.execute(
                    sql: """
                        INSERT INTO operations(id,actor,action,created_at) VALUES ('edit','user','classify',3);
                        UPDATE posting_details SET category_id=NULL, operation_id='edit' WHERE posting_id='meal';
                        """)
            }
            #expect(try BackupValidation.inspect(file) == LedgerStore.migrations.count)
            try await store.queue.write { db in
                let stored = try String.fetchOne(
                    db, sql: "SELECT sql FROM sqlite_schema WHERE name='agent_receipt_no_update'")
                let sql = try #require(stored)
                try db.execute(sql: "DROP TRIGGER agent_receipt_no_update")
                try db.execute(sql: "UPDATE agent_receipts SET source_snapshot=randomblob(32)")
                try db.execute(sql: sql)
            }
            #expect(throws: BackupError.invalid) { try BackupValidation.inspect(file) }
        }
    }

    @Test func backupRejectsAnIncompleteClassificationGroup() async throws {
        try await AgentTestLedger.withLedger { store, file in
            try await store.queue.write { db in
                try db.execute(sql: Self.expense + Self.classification)
                try db.execute(sql: Self.receipt.replacingOccurrences(of: "'group',0,1", with: "'group',0,2"))
            }
            #expect(throws: BackupError.invalid) { try BackupValidation.inspect(file) }
        }
    }
}
