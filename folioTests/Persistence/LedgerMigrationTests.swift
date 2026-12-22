import Foundation
import GRDB
import SQLite3
import Testing

@testable import folio

struct LedgerMigrationTests {
    private func withFile(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder.appendingPathComponent("test.sqlite"))
    }

    /// Check the actual disk file independently of GRDB's open connection.
    private func run(_ sql: String, in file: URL) throws -> Int64 {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        try #require(sqlite3_open(file.path, &handle) == SQLITE_OK)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        try #require(sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK)
        let result = sqlite3_step(statement)
        try #require(result == SQLITE_ROW || result == SQLITE_DONE)
        return result == SQLITE_ROW ? sqlite3_column_int64(statement, 0) : 0
    }

    @Test func openingTwiceMigratesOnceAndPreservesRows() async throws {
        try await withFile { file in
            let store = try await LedgerStore.open(at: file)
            try await store.close()
            #expect(try run("PRAGMA user_version", in: file) == LedgerStore.migrations.count)
            #expect(try run("SELECT count(*) FROM accounts", in: file) == 0)
            _ = try run("INSERT INTO accounts(id,name,kind) VALUES ('a','A','wallet')", in: file)
            let next = try await LedgerStore.open(at: file)
            try await next.close()
            #expect(try run("SELECT count(*) FROM accounts WHERE id='a'", in: file) == 1)
            #expect(try run("SELECT count(*) FROM grdb_migrations", in: file) == LedgerStore.migrations.count)
            #expect(try run("SELECT count(*) FROM pragma_foreign_key_check", in: file) == 0)
        }
    }

    @Test func refusesToOverwriteUnrelatedOrNewerFiles() async throws {
        try await withFile { file in
            _ = try run("CREATE TABLE original (value INTEGER)", in: file)
            _ = try run("INSERT INTO original VALUES (42)", in: file)
            await #expect(throws: LedgerStore.OpenError.self) { try await LedgerStore.open(at: file) }
            #expect(try run("SELECT value FROM original", in: file) == 42)
            #expect(try run("SELECT count(*) FROM sqlite_schema WHERE name='accounts'", in: file) == 0)
        }
        try await withFile { file in
            let store = try await LedgerStore.open(at: file)
            try await store.close()
            _ = try run("INSERT INTO grdb_migrations VALUES ('future')", in: file)
            await #expect(throws: LedgerStore.OpenError.self) { try await LedgerStore.open(at: file) }
            #expect(try run("SELECT count(*) FROM grdb_migrations", in: file) == LedgerStore.migrations.count + 1)
        }
    }

    @Test func reversalUsesTheOriginalBusinessDayAndActualUndoTime() async throws {
        try await withFile { file in
            let store = try await LedgerStore.open(at: file)
            let earlier = Date().addingTimeInterval(-3 * 86_400)
            let bank = try await store.addAccount(name: "Bank", kind: .bank, openingFen: 2_000, date: earlier)
            let id = try await store.record(.init(kind: .expense, amountFen: 500, accountID: bank), date: earlier)
            try await store.reverse(transactionID: id)
            try await store.close()
            let matches = try run(
                """
                SELECT count(*) FROM transactions r JOIN transactions t ON t.id = r.related_id
                WHERE r.kind='reversal' AND r.business_day=t.business_day AND r.occurred_at>t.occurred_at
                """, in: file)
            #expect(matches == 1)
        }
    }

    @Test func missingPostingGuardKeepsExistingLedgerClosed() async throws {
        try await withFile { file in
            let store = try await LedgerStore.open(at: file)
            try await store.addAccount(name: "Bank", kind: .bank, openingFen: 10_000)
            try await store.close()
            _ = try run("DROP TRIGGER validate_journal", in: file)
            await #expect(throws: LedgerStore.OpenError.self) { try await LedgerStore.open(at: file) }
            #expect(try run("SELECT cash_minor FROM v_available_cash", in: file) == 10_000)
        }
    }

    @Test func corruptFileIsNotReplacedWithAnEmptyLedger() async throws {
        try await withFile { file in
            let bytes = Data(repeating: 0x53, count: 1024)
            try bytes.write(to: file)
            await #expect(throws: (any Error).self) { try await LedgerStore.open(at: file) }
            #expect(try Data(contentsOf: file) == bytes)
        }
    }

    @Test func incompleteCreditWritesRollBackBeforeRetrying() async throws {
        try await withFile { file in
            let store = try await LedgerStore.open(at: file)
            let bank = try await store.addAccount(name: "银行", kind: .bank, openingFen: 5000)
            let card = try await store.addCreditAccount(name: "信用卡", kind: .creditCard, statementDay: 1, paymentDay: 10)
            for amount: Int64 in [150, 250] {
                try await store.record(.init(kind: .expense, amountFen: amount, accountID: card))
            }
            _ = try run(
                """
                CREATE TRIGGER interrupt_billing BEFORE UPDATE OF statement_id ON installments
                WHEN NEW.principal_minor=250 AND NEW.statement_id IS NOT NULL
                BEGIN SELECT RAISE(ABORT,'test interruption'); END;
                """, in: file)
            let key = UUID()
            let day = Date()
            await #expect(throws: (any Error).self) {
                try await store.closeStatement(accountID: card, closesOn: day, dueOn: day, requestID: key)
            }
            #expect(try run("SELECT count(*) FROM credit_statements", in: file) == 0)
            #expect(try run("SELECT count(*) FROM installments WHERE statement_id IS NULL", in: file) == 2)
            #expect(try run("SELECT count(*) FROM operations WHERE action='reconcile'", in: file) == 0)
            _ = try run("DROP TRIGGER interrupt_billing", in: file)
            let bill = try await store.closeStatement(accountID: card, closesOn: day, dueOn: day, requestID: key)
            _ = try run(
                """
                CREATE TRIGGER interrupt_payment AFTER UPDATE OF status ON transactions
                WHEN NEW.kind='repayment' AND NEW.status='posted'
                BEGIN SELECT RAISE(ABORT,'test interruption'); END;
                """, in: file)
            let request = UUID()
            await #expect(throws: (any Error).self) {
                try await store.repay(statementID: bill, from: bank, amountFen: 400, requestID: request)
            }
            let before = try await store.snapshot()
            #expect(before.cashFen == 5000 && before.creditAccounts.first?.billedFen == 400)
            #expect(try run("SELECT count(*) FROM transactions WHERE kind='repayment'", in: file) == 0)
            _ = try run("DROP TRIGGER interrupt_payment", in: file)
            try await store.repay(statementID: bill, from: bank, amountFen: 400, requestID: request)
            let paid = try await store.snapshot()
            #expect(paid.cashFen == 4600 && paid.creditAccounts.first?.outstandingFen == 0)
            try await store.close()
        }
    }

    @Test func withdrawnItemsReturnToTheCurrentPaymentAccount() async throws {
        try await withFile { file in
            let store = try await LedgerStore.open(at: file)
            let first = try await store.addAccount(name: "旧卡", kind: .bank, openingFen: 2000)
            let second = try await store.addAccount(name: "新卡", kind: .bank, openingFen: 3000)
            let card = try await store.addCreditAccount(
                name: "消费卡", kind: .creditCard, statementDay: 10, paymentDay: 25,
                payFromID: first, openingDebtFen: 500)
            let bill = try await store.closeStatement(accountID: card, closesOn: Date(), dueOn: Date())
            let terms = CreditTerms(limitFen: nil, statementDay: 15, paymentDay: 20, payFromID: second)
            try await store.updateAccount(accountID: card, name: "新名称", credit: terms)
            let matchesCurrentTerms = """
                SELECT count(*) FROM debt_plans d
                JOIN credit_profiles p ON p.account_id=d.account_id
                JOIN accounts a ON a.id=d.account_id
                WHERE d.name=a.name AND d.pay_from_id IS p.pay_from_id
                """
            #expect(try run(matchesCurrentTerms, in: file) == 0)
            try await store.withdrawStatement(statementID: bill)
            #expect(try run(matchesCurrentTerms, in: file) == 1)
            let saved = try await store.snapshot()
            #expect(saved.creditAccounts.first?.unbilledFen == 500)
            #expect(saved.cashFen == 5000 && saved.todayExpenseFen == 0)
            try await store.close()
        }
    }

    @Test func repaymentsExcludeOnlyActiveHoldsOnTheSelectedBank() async throws {
        try await withFile { file in
            let store = try await LedgerStore.open(at: file)
            let bank = try await store.addAccount(name: "还款账户", kind: .bank, openingFen: 10_000)
            try await store.addAccount(name: "备用金", kind: .cash, openingFen: 50_000)
            let card = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 1, paymentDay: 10, openingDebtFen: 10_000)
            let bill = try await store.closeStatement(accountID: card, closesOn: Date(), dueOn: Date())
            _ = try run(
                """
                INSERT INTO holds(id,account_id,amount_minor,started_at,ended_at) VALUES
                  ('active','\(bank)',2400,1,NULL),('ended','\(bank)',3000,1,2)
                """, in: file)
            let snapshot = try await store.snapshot()
            #expect(snapshot.accounts.first?.balanceFen == 10_000)
            #expect(snapshot.accounts.first?.availableToPayFen == 7600)
            #expect(snapshot.cashFen == 57_600)
            await #expect(throws: CreditError.insufficientFunds) {
                try await store.repay(statementID: bill, from: bank, amountFen: 7601)
            }
            try await store.repay(statementID: bill, from: bank, amountFen: 7600)
            let partial = try await store.snapshot()
            #expect(partial.accounts.first?.availableToPayFen == 0)
            #expect(partial.creditDebtFen == 2400 && partial.cashFen == 50_000)
            _ = try run("UPDATE holds SET ended_at=3 WHERE id='active'", in: file)
            try await store.repay(statementID: bill, from: bank, amountFen: 2400)
            let paid = try await store.snapshot()
            #expect(paid.creditDebtFen == 0 && paid.cashFen == 50_000)
            #expect(paid.todayExpenseFen == 0)
            try await store.close()
        }
    }

    private func createVersionOne(at file: URL) throws {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        try #require(sqlite3_open(file.path, &handle) == SQLITE_OK)
        let url = try #require(Bundle.main.url(forResource: "001_initial", withExtension: "sql"))
        let sql =
            try String(contentsOf: url, encoding: .utf8) + """

                CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY);
                INSERT INTO grdb_migrations VALUES ('001_initial');
                INSERT INTO planning_preferences (id, next_payday, monthly_floor_minor) VALUES (1,'2026-02-10',52000);
                INSERT INTO cash_commitments (id,name,direction,due_on,amount_minor)
                VALUES ('rent','房租','out','2026-02-05',70000);
                INSERT INTO operations(id,actor,action,created_at) VALUES ('user','user','reserve',1);
                INSERT INTO reserve_events(id,operation_id,purpose,amount_minor)
                VALUES ('fund','user','emergency',30000);
                """
        try #require(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
    }

    @Test func upgradingNineteenKeepsPostedCashAndMigrationReceipts() async throws {
        try await withFile { file in
            let old = try DatabaseQueue(path: file.path)
            try LedgerStore.migrator().migrate(old, upTo: "019_expense_refunds")
            try await old.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO accounts(id,name,kind,known_from,is_spendable) VALUES
                            ('bank','工资卡','bank','2025-01-01',1),('equity','期初','equity',NULL,0);
                        INSERT INTO operations(id,actor,action,created_at) VALUES ('bank','user','record',1735689600);
                        INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at)
                            VALUES ('bank','bank','opening','2025-01-01',1735689600);
                        INSERT INTO postings(id,transaction_id,account_id,amount_minor) VALUES
                            ('a','bank','bank',3800),('b','bank','equity',-3800);
                        UPDATE transactions SET status='posted' WHERE id='bank';
                        """)
            }
            try old.close()
            let store = try await LedgerStore.open(at: file)
            let snapshot = try await store.snapshot()
            #expect(snapshot.cashFen == 3800 && snapshot.legacyBatches.isEmpty)
            try await store.close()
            #expect(try BackupValidation.inspect(file) == LedgerStore.migrations.count)
        }
    }

    @Test func interruptedUpgradeRollsBackAllVersionsAndCanRetry() async throws {
        try await withFile { file in
            try createVersionOne(at: file)
            let old = try DatabaseQueue(path: file.path)
            try await old.write { db in
                try db.execute(
                    sql: """
                        CREATE TEMP TRIGGER stop_upgrade BEFORE INSERT ON grdb_migrations
                        WHEN NEW.identifier='004_order_revisions' BEGIN SELECT RAISE(ABORT,'test interruption'); END;
                        """)
            }
            let error = #expect(throws: DatabaseError.self) { try LedgerStore.upgrade(old, from: 1) }
            #expect(error?.message == "test interruption")
            try old.close()
            #expect(try run("PRAGMA user_version", in: file) == 1)
            #expect(try run("SELECT count(*) FROM grdb_migrations", in: file) == 1)
            #expect(try run("SELECT count(*) FROM sqlite_schema WHERE name='one_monthly_occurrence'", in: file) == 0)
            #expect(try run("SELECT amount_minor FROM cash_commitments WHERE id='rent'", in: file) == 70000)
            let next = try await LedgerStore.open(at: file)
            try await next.close()
            #expect(try run("PRAGMA user_version", in: file) == LedgerStore.migrations.count)
            #expect(try run("SELECT amount_minor FROM cash_commitments WHERE id='rent'", in: file) == 70000)
        }
    }

    @Test func upgradeRejectsAReplacedGuardEvenWhenItsNameIsUnchanged() async throws {
        try await withFile { file in
            try createVersionOne(at: file)
            _ = try run("DROP TRIGGER reserve_guard", in: file)
            _ = try run("CREATE TRIGGER reserve_guard BEFORE INSERT ON reserve_events BEGIN SELECT 1; END", in: file)
            await #expect(throws: LedgerStore.OpenError.self) { try await LedgerStore.open(at: file) }
            #expect(try run("PRAGMA user_version", in: file) == 1)
            #expect(try run("SELECT amount_minor FROM reserve_events WHERE id='fund'", in: file) == 30000)
        }
    }

    @Test func v2EvidenceSurvivesImportMigrationAndRepeatedLaunches() async throws {
        try await withFile { file in
            try createVersionOne(at: file)
            let sql = try #require(Bundle.main.url(forResource: "002_planning", withExtension: "sql"))
            var db: OpaquePointer?
            try #require(sqlite3_open(file.path, &db) == SQLITE_OK)
            let script =
                try String(contentsOf: sql, encoding: .utf8) + """
                    INSERT INTO grdb_migrations VALUES ('002_planning');
                    INSERT INTO source_events(id,provider,source_scope,event_type,received_at,amount_minor)
                    VALUES ('legacy','bank','personal','debit',1,1680);
                    """
            let result = sqlite3_exec(db, script, nil, nil, nil)
            sqlite3_close(db)
            try #require(result == SQLITE_OK)
            for _ in 0..<2 {
                let store = try await LedgerStore.open(at: file)
                try await store.close()
                #expect(try run("PRAGMA user_version", in: file) == LedgerStore.migrations.count)
                #expect(try run("SELECT amount_minor FROM source_events WHERE import_id IS NULL", in: file) == 1680)
                #expect(try run("SELECT count(*) FROM pragma_foreign_key_check", in: file) == 0)
            }
            _ = try run("DROP TRIGGER check_import_link", in: file)
            await #expect(throws: LedgerStore.OpenError.self) { try await LedgerStore.open(at: file) }
            #expect(try run("SELECT amount_minor FROM source_events WHERE id='legacy'", in: file) == 1680)
        }
    }

    @Test func upgradesExistingPreferencesWithoutRebuildingTheLedger() async throws {
        try await withFile { file in
            try createVersionOne(at: file)
            let store = try await LedgerStore.open(at: file)
            try await store.close()
            #expect(try run("PRAGMA user_version", in: file) == LedgerStore.migrations.count)
            #expect(try run("SELECT count(*) FROM grdb_migrations", in: file) == LedgerStore.migrations.count)
            let check = """
                SELECT monthly_floor_minor FROM planning_preferences
                WHERE next_payday='2026-02-10' AND reserve_future_credit=1 AND payday_day IS NULL
                """
            #expect(try run(check, in: file) == 52000)
            #expect(try run("SELECT amount_minor FROM cash_commitments WHERE monthly_day IS NULL", in: file) == 70000)
            #expect(try run("SELECT reserved_minor FROM v_reserves WHERE purpose='emergency'", in: file) == 30000)
            #expect(try run("SELECT count(*) FROM pragma_foreign_key_check", in: file) == 0)
        }
    }

    @Test func refusesToUpgradeADamagedOrMislabeledLedger() async throws {
        for problem in [
            "DROP TRIGGER reserve_guard", "DELETE FROM grdb_migrations",
            "PRAGMA user_version=\(LedgerStore.migrations.count + 1)",
        ] {
            try await withFile { file in
                try createVersionOne(at: file)
                _ = try run(problem, in: file)
                await #expect(throws: LedgerStore.OpenError.self) { try await LedgerStore.open(at: file) }
                #expect(try run("SELECT sum(amount_minor) FROM cash_commitments", in: file) == 70000)
                #expect(
                    try run("SELECT count(*) FROM sqlite_schema WHERE name='one_monthly_occurrence'", in: file) == 0)
            }
        }
    }

    @Test func repaymentConsumesOnlyExistingEarmarksAndUndoRestoresExactlyThoseAmounts() async throws {
        try await withFile { file in
            let store = try await LedgerStore.open(at: file)
            let bank = try await store.addAccount(name: "银行", kind: .bank, openingFen: 50_000)
            let card = try await store.addCreditAccount(name: "花呗", kind: .payLater, statementDay: 1, paymentDay: 8)
            let first = try await store.record(.init(kind: .expense, amountFen: 4_000, accountID: card))
            let second = try await store.record(.init(kind: .expense, amountFen: 6_000, accountID: card))
            let bill = try await store.closeStatement(accountID: card, closesOn: Date(), dueOn: Date())
            _ = try run(
                "INSERT INTO operations(id,actor,action,created_at) VALUES ('fund','user','reserve',1)", in: file)
            _ = try run(
                """
                INSERT INTO reserve_events(id,operation_id,purpose,plan_id,amount_minor)
                VALUES ('a','fund','debt','\(first)',3000), ('b','fund','debt','\(second)',5000)
                """, in: file)
            let total = "SELECT sum(reserved_minor) FROM v_reserves WHERE purpose='debt'"
            let before = try await store.snapshot()
            #expect(before.plan.projection?.discretionaryFen == 40_000)
            let key = UUID()
            let tx = try await store.repay(statementID: bill, from: bank, amountFen: 6_000, requestID: key)
            try await store.repay(statementID: bill, from: bank, amountFen: 6_000, requestID: key)
            let after = try await store.snapshot()
            #expect(try run(total, in: file) == 3_000)
            #expect(after.plan.projection?.discretionaryFen == 40_000)
            try await store.reverse(transactionID: tx)
            let restored = try await store.snapshot()
            #expect(try run(total, in: file) == 8_000)
            #expect(restored.plan.projection?.discretionaryFen == 40_000)
            try await store.repay(statementID: bill, from: bank, amountFen: 10_000)
            #expect(try run(total, in: file) == 0)
            let paid = try await store.snapshot()
            #expect(paid.plan.projection?.discretionaryFen == 40_000 && paid.plan.payments.isEmpty)
            try await store.close()
        }
    }

    @Test func oldCombinedSettlementsKeepOneExpenseAndReopenTogetherOnUndo() async throws {
        try await withFile { file in
            try createVersionOne(at: file)
            for sql in [
                "INSERT INTO accounts(id,name,kind,known_from,is_spendable) VALUES ('cash','现金','cash','2025-01-01',1)",
                "INSERT INTO accounts(id,name,kind) VALUES ('cost','支出','expense')",
                "INSERT INTO operations(id,actor,action,created_at) VALUES ('combined','user','record',42)",
                "INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at) VALUES ('combined','combined','expense','2025-01-01',42)",
                "INSERT INTO postings(id,transaction_id,account_id,amount_minor) VALUES ('a','combined','cash',-300), ('b','combined','cost',300)",
                "UPDATE transactions SET status='posted' WHERE id='combined'",
                """
                INSERT INTO cash_commitments(id,name,direction,due_on,amount_minor,settled_by)
                VALUES ('one','水','out','2025-01-01',100,'combined'), ('two','电','out','2025-01-01',200,'combined')
                """,
            ] { _ = try run(sql, in: file) }
            let store = try await LedgerStore.open(at: file)
            let state = try await store.snapshot()
            #expect(state.entries.map(\.id) == ["combined"])
            #expect(state.plan.bills.map(\.id) == ["rent"])
            #expect(try run("SELECT count(*) FROM cash_commitments WHERE settled_by='combined'", in: file) == 2)
            try await store.reverse(transactionID: "combined")
            let after = try await store.snapshot()
            #expect(after.plan.bills.count == 3 && after.cashFen == 0)
            #expect(try run("SELECT count(*) FROM pragma_foreign_key_check", in: file) == 0)
            try await store.close()
        }
    }

    @Test func malformedLegacyPaydayDoesNotHideTheLedger() async throws {
        try await withFile { file in
            try createVersionOne(at: file)
            _ = try run("UPDATE planning_preferences SET next_payday='0000-01-01'", in: file)
            let store = try await LedgerStore.open(at: file)
            try await store.addAccount(name: "钱包", kind: .wallet, openingFen: 120_000)
            let snapshot = try await store.snapshot()
            #expect(snapshot.cashFen == 120_000)
            #expect(snapshot.plan.projection == nil && snapshot.plan.issue == .invalidDate)
            try await store.savePlanning(.init(emergencyFen: 30_000))
            let repaired = try await store.snapshot()
            #expect(repaired.plan.projection?.discretionaryFen == 20_000)
            try await store.close()
        }
    }

    @Test func earlyV2UniqueGuardStillOpensButMissingBothGuardsFails() async throws {
        try await withFile { file in
            let old = try DatabaseQueue(path: file.path)
            try LedgerStore.migrator().migrate(old, upTo: "002_planning")
            try old.close()
            for sql in [
                "DROP TRIGGER bill_link_insert", "DROP TRIGGER bill_link_update", "DROP INDEX bills_by_expense",
                "CREATE UNIQUE INDEX one_expense_per_bill ON cash_commitments(settled_by) WHERE direction='out' AND settled_by IS NOT NULL",
            ] { _ = try run(sql, in: file) }
            let next = try await LedgerStore.open(at: file)
            try await next.close()
            _ = try run("DROP INDEX one_expense_per_bill", in: file)
            await #expect(throws: LedgerStore.OpenError.self) { try await LedgerStore.open(at: file) }
        }
    }

    @Test func interruptedLinkDoesNotLeaveAnExpenseOrCategoryBehind() async throws {
        try await withFile { file in
            let store = try await LedgerStore.open(at: file)
            let bank = try await store.addAccount(name: "银行卡", kind: .bank, openingFen: 10_000)
            try await store.addBill(name: "公交卡", amountFen: 2_000, dueOn: BusinessDay.local(Date()))
            let snapshot = try await store.snapshot()
            let bill = try #require(snapshot.plan.bills.first)
            let start = try run("SELECT count(*) FROM operations", in: file)
            _ = try run(
                """
                CREATE TRIGGER interrupt_link BEFORE UPDATE OF settled_by ON cash_commitments
                WHEN NEW.settled_by IS NOT NULL
                BEGIN SELECT RAISE(ABORT,'interrupted attachment'); END;
                """, in: file)
            let key = UUID()
            let draft = EntryDraft(kind: .expense, amountFen: 2_000, accountID: bank, category: "交通")
            await #expect(throws: (any Error).self) {
                try await store.record(draft, requestID: key, settling: bill)
            }
            let after = try await store.snapshot()
            #expect(after.cashFen == 10_000 && after.entries.isEmpty && after.plan.bills == [bill])
            #expect(try run("SELECT count(*) FROM categories", in: file) == 0)
            #expect(try run("SELECT count(*) FROM operations", in: file) == start)
            _ = try run("DROP TRIGGER interrupt_link", in: file)
            try await store.record(draft, requestID: key, settling: bill)
            let retry = try await store.snapshot()
            #expect(retry.plan.bills.isEmpty && retry.entries.count == 1 && retry.cashFen == 8_000)
            #expect(retry.plan.projection?.discretionaryFen == 8_000)
            try await store.close()
        }
    }
}

extension LedgerMigrationTests {
    @Test func upgradingVersionFourRetainsExistingGoalsAndTheirEarmarks() async throws {
        try await withFile { file in
            try createVersionOne(at: file)
            var handle: OpaquePointer?
            try #require(sqlite3_open(file.path, &handle) == SQLITE_OK)
            for name in ["002_planning", "003_imports", "004_order_revisions"] {
                let sql = try #require(Bundle.main.url(forResource: name, withExtension: "sql"))
                let migration =
                    try String(contentsOf: sql, encoding: .utf8) + "\nINSERT INTO grdb_migrations VALUES ('\(name)');"
                try #require(sqlite3_exec(handle, migration, nil, nil, nil) == SQLITE_OK)
            }
            sqlite3_close(handle)
            _ = try run("INSERT INTO goals(id,name,target_minor,status) VALUES ('book','图书',8000,'saving')", in: file)
            _ = try run(
                "INSERT INTO reserve_events(id,operation_id,purpose,goal_id,amount_minor) VALUES ('g','user','goal','book',2000)",
                in: file)
            for _ in 0..<2 {
                let store = try await LedgerStore.open(at: file)
                try await store.close()
                #expect(try run("PRAGMA user_version", in: file) == LedgerStore.migrations.count)
                #expect(
                    try run(
                        "SELECT count(*) FROM goals WHERE revision=0 AND target_minor=8000 AND note IS NULL", in: file)
                        == 1)
                #expect(try run("SELECT reserved_minor FROM v_reserves WHERE goal_id='book'", in: file) == 2000)
                #expect(try run("SELECT count(*) FROM goal_purchases", in: file) == 0)
            }
            _ = try run("DROP INDEX one_wish_per_expense", in: file)
            await #expect(throws: LedgerStore.OpenError.self) { try await LedgerStore.open(at: file) }
        }
    }

    @Test func importedConflictsRemainTraceableWhenUpgradingFromVersionThree() async throws {
        try await withFile { file in
            try createVersionOne(at: file)
            var db: OpaquePointer?
            try #require(sqlite3_open(file.path, &db) == SQLITE_OK)
            for name in ["002_planning", "003_imports"] {
                let url = try #require(Bundle.main.url(forResource: name, withExtension: "sql"))
                let script =
                    try String(contentsOf: url, encoding: .utf8) + "\nINSERT INTO grdb_migrations VALUES ('\(name)');"
                try #require(sqlite3_exec(db, script, nil, nil, nil) == SQLITE_OK)
            }
            let rows = """
                INSERT INTO operations(id,actor,action,created_at) VALUES ('b','user','import',1000);
                INSERT INTO import_batches(id,operation_id,provider,payload_hash) VALUES ('b','b','bank','demo');
                INSERT INTO source_events(id,provider,source_scope,event_type,external_id,received_at,occurred_at,
                    amount_minor,state,conflicts_with,import_id,review_reason)
                VALUES ('original','bank','main','debit','abc',123,123,10000,'ignored',NULL,'b','conflict'),
                       ('change','bank','main','debit','abc',123,123,10700,'conflict','original','b','conflict');
                """
            let result = sqlite3_exec(db, rows, nil, nil, nil)
            sqlite3_close(db)
            try #require(result == SQLITE_OK)
            let store = try await LedgerStore.open(at: file)
            let pending = try await store.snapshot().imports.pending
            try #require(pending.count == 1)
            #expect(pending[0].conflictsWith == "original" && pending[0].line.amountFen == 10700)
            try await store.close()
            #expect(try run("SELECT amount_minor FROM source_events WHERE id='original'", in: file) == 10000)
            #expect(try run("SELECT count(*) FROM pragma_foreign_key_check", in: file) == 0)
            #expect(try run("SELECT count(*) FROM grdb_migrations", in: file) == LedgerStore.migrations.count)
        }
    }
}
