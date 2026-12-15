import SQLite3
import Testing

struct JournalTests {
    /// ¥100 opening balance, one draft payment and a spare draft for attempted reparenting.
    private func fixture() throws -> TestDatabase {
        let db = try TestDatabase()
        try db.execute(
            """
            INSERT INTO accounts(id,name,kind,known_from) VALUES
              ('bank','Bank','bank','2026-12-01'), ('food','Food','expense','2026-12-01'),
              ('equity','Opening','equity','2026-12-01'), ('new','Unknown','wallet',NULL);
            INSERT INTO operations(id,actor,action,created_at) VALUES
              ('o1','user','record',1), ('o2','user','record',2), ('o3','user','record',3);
            INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at) VALUES
              ('initial','o1','opening','2026-12-01',1),
              ('cup','o2','expense','2026-12-15',2),
              ('spare','o3','expense','2026-12-15',3);
            INSERT INTO postings(id,transaction_id,account_id,amount_minor) VALUES
              ('seed','initial','bank',10000), ('offset','initial','equity',-10000);
            UPDATE transactions SET status='posted' WHERE id='initial';
            """)
        return db
    }

    private let coffee = """
        INSERT INTO postings(id,transaction_id,account_id,amount_minor) VALUES
          ('debit','cup','food',1680), ('credit','cup','bank',-1680);
        """
    private let post = "UPDATE transactions SET status='posted' WHERE id='cup'"
    private let balance = "SELECT balance_minor FROM v_account_balances WHERE account_id='bank'"

    @Test func migrationEnablesReferentialIntegrity() throws {
        let db = try fixture()
        #expect(try db.integer("PRAGMA foreign_keys") == 1)
        #expect(try db.integer("PRAGMA recursive_triggers") == 1)
        #expect(try db.text("PRAGMA integrity_check") == "ok")
        #expect(try db.integer("SELECT COUNT(*) FROM pragma_foreign_key_check") == 0)
        let error = #expect(throws: TestDatabase.Failure.self) {
            try db.execute(
                "INSERT INTO postings(id,transaction_id,account_id,amount_minor) VALUES ('a','cup','missing',1)")
        }
        #expect(error?.code == SQLITE_CONSTRAINT)
    }

    @Test func onlyPostedAmountsAffectKnownBalances() throws {
        let db = try fixture()
        try db.execute(coffee)
        #expect(try db.integer(balance) == 10_000)
        try db.execute(post)
        #expect(try db.integer(balance) == 8_320)
        #expect(try db.integer("SELECT balance_minor IS NULL FROM v_account_balances WHERE account_id='new'") == 1)
    }

    @Test(arguments: [
        "",
        "('a','cup','food',1680),('b','cup','bank',-1679)",
        "('a','cup','bank',1680),('b','cup','bank',-1680)",
    ])
    func rejectsEmptyUnbalancedAndSingleAccountEntries(lines: String) throws {
        let db = try fixture()
        if !lines.isEmpty {
            try db.execute("INSERT INTO postings(id,transaction_id,account_id,amount_minor) VALUES " + lines)
        }
        let error = #expect(throws: TestDatabase.Failure.self) { try db.execute(post) }
        #expect(error?.code == SQLITE_CONSTRAINT)
        #expect(try db.text("SELECT status FROM transactions WHERE id='cup'") == "draft")
        #expect(try db.integer(balance) == 10_000)
    }

    @Test(arguments: [
        "UPDATE transactions SET status='draft' WHERE id='cup'",
        "UPDATE transactions SET business_day='2026-12-14' WHERE id='cup'",
        "DELETE FROM transactions WHERE id='cup'",
        "INSERT INTO postings(id,transaction_id,account_id,amount_minor) VALUES ('extra','cup','food',1)",
        "UPDATE postings SET amount_minor=1 WHERE id='debit'",
        "DELETE FROM postings WHERE id='credit'",
        "UPDATE postings SET transaction_id='spare' WHERE id='debit'",
        "UPDATE postings SET transaction_id='cup' WHERE id='loose'",
        "INSERT OR REPLACE INTO postings(id,transaction_id,account_id,amount_minor) VALUES ('credit','spare','bank',1)",
    ])
    func postedHistoryCannotBeRewritten(sql: String) throws {
        let db = try fixture()
        try db.execute(coffee)
        try db.execute(post)
        try db.execute(
            "INSERT INTO postings(id,transaction_id,account_id,amount_minor) VALUES ('loose','spare','bank',1)")
        let error = #expect(throws: TestDatabase.Failure.self) { try db.execute(sql) }
        #expect(error?.code == SQLITE_CONSTRAINT)
        #expect(try db.integer(balance) == 8_320)
    }

    @Test func cannotBypassPostingValidationWithDirectInsert() throws {
        let db = try fixture()
        try db.execute("INSERT INTO operations(id,actor,action,created_at) VALUES ('o4','user','record',4)")
        let error = #expect(throws: TestDatabase.Failure.self) {
            try db.execute(
                """
                INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at,status)
                VALUES ('invalid','o4','expense','2026-12-16',4,'posted')
                """)
        }
        #expect(error?.code == SQLITE_CONSTRAINT)
    }

    @Test func failedPostingCanRollBackAndRetryWithoutResidualLines() throws {
        let db = try fixture()
        try db.execute(
            "BEGIN; INSERT INTO postings(id,transaction_id,account_id,amount_minor) VALUES ('debit','cup','food',1680)")
        let error = #expect(throws: TestDatabase.Failure.self) { try db.execute(post) }
        #expect(error?.code == SQLITE_CONSTRAINT)
        try db.execute("ROLLBACK")
        #expect(try db.integer("SELECT COUNT(*) FROM postings WHERE transaction_id='cup'") == 0)
        try db.execute("BEGIN; " + coffee + post + "; COMMIT")
        #expect(try db.integer(balance) == 8_320)
    }

    @Test func reversalMustExactlyOffsetOriginalLinesAndCanOnlyPostOnce() throws {
        let db = try fixture()
        try db.execute(coffee)
        try db.execute(post)
        try db.execute(
            """
            UPDATE transactions SET kind='reversal',related_id='cup' WHERE id='spare';
            INSERT INTO postings(id,transaction_id,account_id,amount_minor,reverses_id) VALUES
              ('r1','spare','food',-1679,'debit'), ('r2','spare','bank',1679,'credit');
            """)
        let reverse = "UPDATE transactions SET status='posted' WHERE id='spare'"
        let mismatch = #expect(throws: TestDatabase.Failure.self) { try db.execute(reverse) }
        #expect(mismatch?.code == SQLITE_CONSTRAINT)
        #expect(try db.integer(balance) == 8_320)

        try db.execute(
            "UPDATE postings SET amount_minor=CASE id WHEN 'r1' THEN -1680 ELSE 1680 END WHERE transaction_id='spare'")
        try db.execute(reverse)
        #expect(try db.integer(balance) == 10_000)
        try db.execute(
            """
            INSERT INTO operations(id,actor,action,created_at) VALUES ('o4','user','record',4);
            INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at,related_id)
            VALUES ('duplicate','o4','reversal','2026-12-16',4,'cup');
            INSERT INTO postings(id,transaction_id,account_id,amount_minor,reverses_id) VALUES
              ('r3','duplicate','food',-1680,'debit'), ('r4','duplicate','bank',1680,'credit');
            """)
        let repeated = #expect(throws: TestDatabase.Failure.self) {
            try db.execute("UPDATE transactions SET status='posted' WHERE id='duplicate'")
        }
        #expect(repeated?.code == SQLITE_CONSTRAINT)
        #expect(try db.integer(balance) == 10_000)
    }
}
