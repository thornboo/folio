import Foundation
import SQLite3
import Testing

@testable import folio

struct BackupSafetyTests {
    private let password = UUID().uuidString

    private func withFolder(_ work: (URL) async throws -> Void) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await work(folder)
    }

    private func execute(_ sql: String, in file: URL) throws {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        try #require(sqlite3_open(file.path, &handle) == SQLITE_OK)
        try #require(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
    }

    private func encryptDatabase(_ file: URL) throws -> Data {
        try BackupCipher.seal(Data(count: 8) + Data(contentsOf: file), password: password)
    }

    // Build an inconsistent image while preserving the exact expected schema.
    private func skipping(_ trigger: String, _ update: String) throws -> String {
        let definition = try TestDatabase().text(
            "SELECT sql FROM sqlite_schema WHERE type='trigger' AND name='\(trigger)'")
        return "DROP TRIGGER \(trigger); \(update); \(definition);"
    }

    @Test func fileReadIsBoundedAndNeverExportsRawNames() async throws {
        try await withFolder { folder in
            let ledger = folder.appending(path: "ledger.sqlite")
            let store = try await LedgerStore.open(at: ledger)
            let accountName = UUID().uuidString
            try await store.addAccount(name: accountName, kind: .bank, openingFen: 99_123)
            let date = Date(timeIntervalSince1970: 1_765_432_100)
            let encrypted = try await LedgerBackup.export(store, password: password, now: date)
            let file = folder.appending(path: "folio.foliobackup")
            try encrypted.write(to: file)
            #expect(encrypted.range(of: Data("SQLite format 3".utf8)) == nil)
            #expect(encrypted.range(of: Data(accountName.utf8)) == nil)
            #expect(encrypted.range(of: Data(password.utf8)) == nil)
            let data = try await BackupFiles.read(file)
            #expect(data == encrypted)
            let summary = try await LedgerBackup.preview(data, password: password)
            #expect(summary.createdAt == date && summary.cashFen == 99_123)
            #expect(summary.version == LedgerStore.migrations.count && summary.entryCount == 0)
            await #expect(throws: BackupError.unreadable) { try await BackupFiles.read(folder) }
            await #expect(throws: BackupError.unreadable) {
                try await BackupFiles.read(try #require(URL(string: "https://example.org")))
            }
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: UInt64(BackupCipher.maxFileBytes + 1))
            try handle.close()
            await #expect(throws: BackupError.tooLarge) { try await BackupFiles.read(file) }
            try await store.close()
        }
    }

    @Test func aClosedWishLinkRequiresItsCompensatingSavingsMovement() async throws {
        try await withFolder { folder in
            let file = folder.appending(path: "ledger.sqlite")
            let store = try await LedgerStore.open(at: file)
            let bank = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 10_000)
            try await store.addWish(.init(name: "图书", targetFen: 1000))
            let watching = try #require(try await store.snapshot().wishes.first)
            try await store.adjustWish(watching, by: 500)
            let wish = try #require(try await store.snapshot().wishes.first)
            try await store.recordWishPurchase(wish, from: bank, amountFen: 1000)
            let encrypted = try await LedgerBackup.export(store, password: password)
            try await store.close()
            let staging = folder.appending(path: "staging.sqlite")
            try BackupCipher.open(encrypted, password: password).dropFirst(8).write(to: staging)
            try execute(
                """
                INSERT INTO operations(id,actor,action,created_at) VALUES ('detached','user','plan',1);
                UPDATE goal_purchases SET unlinked_by='detached';
                UPDATE goals SET status='saving',revision=revision+1;
                """, in: staging)
            let tampered = try encryptDatabase(staging)
            await #expect(throws: BackupError.invalid) {
                try await LedgerBackup.preview(tampered, password: password)
            }
        }
    }

    @Test func savingsLinksMustMatchTheTransferDirectionAndCombinedAmount() async throws {
        try await withFolder { folder in
            let file = folder.appending(path: "ledger.sqlite")
            let store = try await LedgerStore.open(at: file)
            let bank = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000)
            let other = try await store.addAccount(name: "储蓄卡", kind: .bank, openingFen: 0)
            try await store.savePlanning(.init(dailyFloorFen: 1000))
            for name in ["旅行", "长期储蓄"] {
                let id = try await store.addSavingsGoal(.init(name: name))
                let state = try await store.snapshot()
                let goal = try #require(state.savings.goals.first { $0.id == id })
                try await store.applySavings(.reserve(accountID: bank, amountFen: 10_000), to: goal)
            }
            let transfer = try await store.record(
                .init(kind: .transfer, amountFen: 80_000, accountID: bank, destinationID: other))
            for goal in try await store.snapshot().savings.goals {
                try await store.applySavings(
                    .transfer(entryID: transfer, amountFen: 35_000, movedFen: 10_000), to: goal)
            }
            let original = try await LedgerBackup.export(store, password: password)
            let image = try BackupCipher.open(original, password: password).dropFirst(8)
            let staging = folder.appending(path: "staging.sqlite")
            let vault = RecoveryVault(ledgerFile: file)
            let mutations = [
                // Each link still fits by itself after reducing the transfer from 800 to 600 yuan.
                try skipping(
                    "line_update_guard",
                    "UPDATE postings SET amount_minor=amount_minor/4*3 WHERE transaction_id='\(transfer)'"),
                try skipping(
                    "line_update_guard",
                    "UPDATE postings SET amount_minor=-amount_minor WHERE transaction_id='\(transfer)'"),
                // Leaving the original reserve in place would count the same money twice.
                try skipping("close_savings_event", "UPDATE savings_events SET moved_minor=0 WHERE kind='transfer'"),
                try skipping(
                    "close_savings_event", "UPDATE savings_events SET moved_minor=amount_minor WHERE kind='transfer'"),
                """
                INSERT INTO operations(id,actor,action,created_at,undo_of)
                SELECT 'unpaired','user','undo',1,operation_id FROM savings_events LIMIT 1;
                """,
            ]
            for sql in mutations {
                try image.write(to: staging)
                try execute(sql, in: staging)
                let tampered = try encryptDatabase(staging)
                await #expect(throws: BackupError.invalid) {
                    try await LedgerBackup.restore(tampered, password: password, to: store, recovery: vault)
                }
            }
            #expect(try vault.copies().isEmpty)
            #expect(try await store.snapshot().savings.totalFen == 70_000)
            try await store.close()
        }
    }

    @Test func authenticatedInvalidLedgersCannotReplaceAnyData() async throws {
        try await withFolder { folder in
            let file = folder.appending(path: "ledger.sqlite")
            let live = try await LedgerStore.open(at: file)
            let bank = try await live.addAccount(name: "保留", kind: .bank, openingFen: 15_000)
            let vault = RecoveryVault(ledgerFile: file)
            let original = try await LedgerBackup.export(live, password: password)
            let archive = try vault.save(original)
            let image = try BackupCipher.open(original, password: password).dropFirst(8)
            let staging = folder.appending(path: "altered.sqlite")
            let mutations: [(String, BackupError)] = [
                ("PRAGMA user_version=0", .invalid),
                ("PRAGMA user_version=999", .newerLedger),
                ("INSERT INTO grdb_migrations VALUES ('unexpected')", .invalid),
                ("DELETE FROM grdb_migrations WHERE identifier='002_planning'", .invalid),
                (
                    "DROP TRIGGER validate_journal; CREATE TRIGGER validate_journal BEFORE UPDATE ON transactions BEGIN SELECT 1; END",
                    .invalid
                ),
                ("CREATE TABLE foreign_data(id TEXT)", .invalid),
                (
                    "INSERT INTO goals(id,name,target_minor,status,revision) VALUES ('orphan','耳机',100,'achieved',1)",
                    .invalid
                ),
                (
                    "INSERT INTO goals(id,name,target_minor,cooling_until) VALUES ('bad','耳机',100,9223372036854775807)",
                    .invalid
                ),
                (
                    """
                    INSERT INTO operations(id,actor,action,created_at) VALUES ('batch','user','import',1);
                    INSERT INTO import_batches(id,operation_id,provider,payload_hash) VALUES ('b','batch','alipay','hash');
                    INSERT INTO source_events(id,provider,source_scope,event_type,received_at,occurred_at,amount_minor,state,import_id)
                    VALUES ('event','alipay','scope','payment',1,1,15000,'accepted','b');
                    INSERT INTO source_links(id,event_id,transaction_id,operation_id,import_id,created_entry)
                    SELECT 'bad-link','event',id,'batch','b',0 FROM transactions LIMIT 1;
                        UPDATE import_batches SET undone_by='batch' WHERE id='b';
                    """, .invalid
                ),
                (
                    """
                    INSERT INTO operations(id,actor,action,created_at) VALUES ('bad-reversal','user','undo',1);
                    INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at,related_id)
                    SELECT 'bad-reversal','bad-reversal','reversal','1970-01-01',1,id FROM transactions LIMIT 1;
                    INSERT INTO postings(id,transaction_id,account_id,amount_minor,reverses_id)
                    SELECT 'undo-'||id,'bad-reversal',account_id,-amount_minor,id FROM postings;
                    UPDATE transactions SET status='posted' WHERE id='bad-reversal';
                    """, .invalid
                ),
                (
                    "INSERT INTO operations(id,actor,action,created_at) VALUES ('bad','user','plan',9223372036854775807)",
                    .invalid
                ),
                (
                    """
                    INSERT INTO accounts(id,name,kind,is_spendable,known_from)
                    VALUES ('é','壹','wallet',1,'2025-01-01'), ('e\u{301}','贰','wallet',1,'2025-01-01')
                    """, .invalid
                ),
                (
                    """
                    INSERT INTO operations(id,actor,action,created_at)
                    VALUES ('é','user','plan',1),('e\u{301}','user','plan',1);
                    INSERT INTO savings_goals(id,name) VALUES ('é','旅行'),('e\u{301}','长期储蓄');
                    """, .invalid
                ),
                (
                    """
                    INSERT INTO cash_commitments(id,name,direction,due_on,amount_minor,monthly_day)
                    VALUES ('1','A','out','0001-01-01',1,1),('2','B','out','0001-01-01',1,1),('3','C','out','0001-01-01',1,1)
                    """, .invalid
                ),
                (
                    """
                    INSERT INTO accounts(id,name,kind) VALUES ('food','餐饮','expense');
                    INSERT INTO operations(id,actor,action,created_at) VALUES ('split','user','record',1);
                    INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at)
                    VALUES ('split','split','expense','2025-01-01',1);
                    INSERT INTO postings(id,transaction_id,account_id,amount_minor) VALUES ('p','split','food',100);
                    INSERT INTO postings(id,transaction_id,account_id,amount_minor)
                    SELECT 'n1','split',id,-40 FROM accounts WHERE kind='bank';
                    INSERT INTO postings(id,transaction_id,account_id,amount_minor)
                    SELECT 'n2','split',id,-60 FROM accounts WHERE kind='bank';
                    UPDATE transactions SET status='posted' WHERE id='split';
                    """, .invalid
                ),
                ("PRAGMA foreign_keys=OFF; INSERT INTO party_aliases VALUES('missing','bank','Account')", .invalid),
                (
                    "INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at) SELECT 'unfinished',id,'income','2025-05-01',1 FROM operations LIMIT 1",
                    .invalid
                ),
                (
                    try skipping("line_update_guard", "UPDATE postings SET amount_minor=100 WHERE amount_minor>0"),
                    .invalid
                ),
            ]
            for (sql, error) in mutations {
                try image.write(to: staging)
                try execute(sql, in: staging)
                let broken = try encryptDatabase(staging)
                await #expect(throws: error) {
                    try await LedgerBackup.restore(broken, password: password, to: live, recovery: vault)
                }
            }
            for malformed in [Data(count: 100), image.dropLast(), image + Data([0])] {
                let broken = try BackupCipher.seal(Data(count: 8) + malformed, password: password)
                await #expect(throws: BackupError.invalid) {
                    try await LedgerBackup.restore(broken, password: password, to: live, recovery: vault)
                }
            }
            await #expect(throws: BackupCipher.Failure.authentication) {
                try await LedgerBackup.restore(original, password: UUID().uuidString, to: live, recovery: vault)
            }
            let after = try await live.snapshot()
            #expect(after.cashFen == 15_000 && after.accounts.map(\.id) == [bank])
            #expect(try vault.copies() == [archive])
            #expect(try Data(contentsOf: archive) == original)
            try await live.close()
        }
    }

    @Test func anInterruptedSQLiteCopyRollsBackAndRetainsExistingRecovery() async throws {
        try await withFolder { folder in
            let file = folder.appending(path: "live.sqlite")
            let live = try await LedgerStore.open(at: file)
            let bank = try await live.addAccount(name: "原账户", kind: .bank, openingFen: 99_800)
            let previous = try await LedgerBackup.export(live, password: password)
            let vault = RecoveryVault(ledgerFile: file)
            let copy = try vault.save(previous)
            let other = try await LedgerStore.open(at: folder.appending(path: "other.sqlite"))
            try await other.addAccount(name: "新账户", kind: .wallet, openingFen: 9)
            let replacement = try await LedgerBackup.export(other, password: password)
            try await other.close()
            await #expect(throws: BackupError.interrupted) {
                try await LedgerBackup.restore(replacement, password: password, to: live, recovery: vault) {
                    throw CancellationError()
                }
            }
            #expect(try vault.copies() == [copy])
            #expect(try Data(contentsOf: copy) == previous)
            #expect(try await live.snapshot().accounts.map(\.id) == [bank])
            try await live.close()
            let reopened = try await LedgerStore.open(at: file)
            #expect(try await reopened.snapshot().cashFen == 99_800)
            try await LedgerBackup.restore(replacement, password: password, to: reopened, recovery: vault)
            #expect(try await reopened.snapshot().cashFen == 9)
            #expect(try vault.copies().count == 1 && !FileManager.default.fileExists(atPath: copy.path))
            let newCopy = try #require(vault.copies().first)
            let safety = try await LedgerBackup.preview(BackupFiles.read(newCopy), password: password)
            #expect(safety.cashFen == 99_800)
            try await reopened.close()
        }
    }

    @Test func exportIncludesCommittedPagesStillInTheWriteAheadLog() async throws {
        try await withFolder { folder in
            let file = folder.appending(path: "wal.sqlite")
            try execute("PRAGMA journal_mode=WAL", in: file)
            let store = try await LedgerStore.open(at: file)
            let account = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 90_000)
            try await store.record(.init(kind: .expense, amountFen: 2_000, accountID: account))
            let wal = URL(fileURLWithPath: file.path + "-wal")
            #expect((try wal.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0)
            let data = try await LedgerBackup.export(store, password: password)
            let summary = try await LedgerBackup.preview(data, password: password)
            #expect(summary.cashFen == 88_000 && summary.entryCount == 1)
            try await store.record(.init(kind: .income, amountFen: 1_000, accountID: account))
            try await LedgerBackup.restore(
                data, password: password, to: store, recovery: RecoveryVault(ledgerFile: file))
            try await store.close()
            let reopened = try await LedgerStore.open(at: file)
            #expect(try await reopened.snapshot().cashFen == 88_000)
            try await reopened.close()
        }
    }

    @Test func failedSafetyCopyAbortsBeforeReplacement() async throws {
        try await withFolder { folder in
            let file = folder.appending(path: "live.sqlite")
            let live = try await LedgerStore.open(at: file)
            let empty = try await LedgerBackup.export(live, password: password)
            try await live.addAccount(name: "现金", kind: .cash, openingFen: 850)
            try Data().write(to: folder.appending(path: "Recovery"))
            await #expect(throws: BackupError.recoveryCopy) {
                try await LedgerBackup.restore(
                    empty, password: password, to: live, recovery: RecoveryVault(ledgerFile: file))
            }
            #expect(try await live.snapshot().cashFen == 850)
            try await live.close()
        }
    }

    @Test func supportedHistoricalSchemasAreMigratedOnlyOnIsolatedCopies() async throws {
        try await withFolder { folder in
            let file = folder.appending(path: "early.sqlite")
            try execute("CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY)", in: file)
            for (index, name) in LedgerStore.migrations.enumerated() {
                let url = try #require(Bundle.main.url(forResource: name, withExtension: "sql"))
                try execute(
                    try String(contentsOf: url, encoding: .utf8) + "\nINSERT INTO grdb_migrations VALUES ('\(name)');",
                    in: file)
                if index == 0 {
                    try execute(
                        "INSERT INTO accounts(id,name,kind,is_spendable,known_from) VALUES ('a','零钱','wallet',1,'2025-01-01')",
                        in: file)
                }
                if index == 1 {
                    try execute(
                        """
                        DROP TRIGGER bill_link_insert; DROP TRIGGER bill_link_update; DROP INDEX bills_by_expense;
                        CREATE UNIQUE INDEX one_expense_per_bill ON cash_commitments(settled_by)
                            WHERE direction = 'out' AND settled_by IS NOT NULL;
                        """, in: file)
                }
                if name == "005_wishlist" {
                    try execute(
                        """
                        INSERT INTO goals(id,name,target_minor,status) VALUES ('book','图书',8000,'saving');
                        INSERT INTO operations(id,actor,action,created_at) VALUES ('hold','user','reserve',1);
                        INSERT INTO reserve_events(id,operation_id,purpose,goal_id,amount_minor)
                        VALUES ('original','hold','goal','book',2000);
                        """, in: file)
                }
                let original = try Data(contentsOf: file)
                let encrypted = try encryptDatabase(file)
                let summary = try await LedgerBackup.preview(encrypted, password: password)
                #expect(summary.accountCount == 1 && summary.version == index + 1)
                #expect(summary.savingsCount == 0 && summary.savingsFen == 0)
                if name == "005_wishlist" {
                    let destination = folder.appending(path: "live.sqlite")
                    let store = try await LedgerStore.open(at: destination)
                    try await LedgerBackup.restore(
                        encrypted, password: password, to: store, recovery: RecoveryVault(ledgerFile: destination))
                    let restored = try await store.snapshot()
                    #expect(restored.accounts.map(\.id) == ["a"])
                    #expect(restored.wishes.first?.reservedFen == 2000 && restored.plan.wishesFen == 2000)
                    #expect(restored.savings.goals.isEmpty && restored.plan.savingsFen == 0)
                    try await store.close()
                }
                #expect(try Data(contentsOf: file) == original)
            }
        }
    }
}
