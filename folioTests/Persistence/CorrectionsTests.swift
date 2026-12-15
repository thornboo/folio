import SQLite3
import Testing

struct CorrectionsTests {
    private func fixture() throws -> TestDatabase {
        let db = try TestDatabase()
        try db.execute(
            """
            INSERT INTO accounts(id,name,kind,known_from,is_spendable) VALUES
              ('bank','Bank','bank','2026-12-15',1), ('opening','Opening','equity',NULL,0),
              ('food','Food','expense',NULL,0), ('travel','Travel','expense',NULL,0),
              ('income','Income','income',NULL,0), ('pending','Pending','suspense',NULL,0),
              ('other','Other pending','suspense',NULL,0);
            """)
        try draft("initial", kind: "opening", from: "opening", to: "bank", fen: 10_000, in: db)
        try post("initial", in: db)
        return db
    }

    private func draft(
        _ id: String, kind: String, from: String, to: String, fen: Int,
        related: String? = nil, day: String = "2026-12-15", in db: TestDatabase
    ) throws {
        let relatedID = related.map { "'\($0)'" } ?? "NULL"
        try db.execute(
            """
            INSERT INTO operations(id,actor,action,created_at) VALUES ('\(id)','user','record',1);
            INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at,related_id)
              VALUES ('\(id)','\(id)','\(kind)','\(day)',1,\(relatedID));
            INSERT INTO postings(id,transaction_id,account_id,amount_minor) VALUES
              ('\(id)-from','\(id)','\(from)',-\(fen)), ('\(id)-to','\(id)','\(to)',\(fen));
            """)
    }

    private func post(_ id: String, in db: TestDatabase) throws {
        try db.execute("UPDATE transactions SET status='posted' WHERE id='\(id)'")
    }

    private func expectRejected(_ id: String, in db: TestDatabase) throws {
        let error = #expect(throws: TestDatabase.Failure.self) { try post(id, in: db) }
        #expect(error?.code == SQLITE_CONSTRAINT, "\(id)")
        #expect(try db.text("SELECT status FROM transactions WHERE id='\(id)'") == "draft")
    }

    private func reverse(_ id: String, in db: TestDatabase) throws {
        try db.execute(
            """
            INSERT INTO operations(id,actor,action,created_at,undo_of)
              VALUES ('undo-\(id)','user','undo',2,'\(id)');
            INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at,related_id)
              VALUES ('undo-\(id)','undo-\(id)','reversal','2026-12-16',2,'\(id)');
            INSERT INTO postings(id,transaction_id,account_id,amount_minor,reverses_id)
              SELECT 'undo-' || id, 'undo-\(id)', account_id, -amount_minor, id
              FROM postings WHERE transaction_id='\(id)';
            """)
        try post("undo-\(id)", in: db)
    }

    private func balance(_ account: String, in db: TestDatabase) throws -> Int64 {
        try db.integer("SELECT balance_minor FROM v_account_balances WHERE account_id='\(account)'")
    }

    @Test func historyBeforeOpeningCountsAsSpendingWithoutChangingCurrentCash() throws {
        let db = try fixture()
        try draft("today", kind: "expense", from: "bank", to: "food", fen: 2_000, in: db)
        try post("today", in: db)
        #expect(try balance("bank", in: db) == 8_000)

        try draft("earlier", kind: "expense", from: "bank", to: "food", fen: 600, day: "2026-12-14", in: db)
        try post("earlier", in: db)
        #expect(try db.integer("SELECT sum(amount_minor) FROM v_posted_lines WHERE account_kind='expense'") == 2_600)
        #expect(try balance("bank", in: db) == 8_000)
        #expect(try db.integer("SELECT cash_minor FROM v_available_cash") == 8_000)
    }

    @Test func pendingTransferCanOnlyClearItsOwnSuspenseOnceUntilReversed() throws {
        let db = try fixture()
        try draft("transfer", kind: "pending_transfer", from: "bank", to: "pending", fen: 3_000, in: db)
        try post("transfer", in: db)

        for (id, source, fen) in [
            ("wrong", "other", 3_000), ("partial", "pending", 2_999), ("over", "pending", 3_001),
        ] {
            try draft(id, kind: "reclassification", from: source, to: "food", fen: fen, related: "transfer", in: db)
            try expectRejected(id, in: db)
        }
        // Even a balanced entry clearing the exact suspense amount cannot charge the bank again.
        try draft(
            "again", kind: "reclassification", from: "pending", to: "food", fen: 3_000, related: "transfer", in: db)
        try db.execute(
            """
            INSERT INTO postings(id,transaction_id,account_id,amount_minor) VALUES
              ('extra-bank','again','bank',-100), ('extra-food','again','food',100);
            """)
        try expectRejected("again", in: db)
        #expect(try balance("bank", in: db) == 7_000)
        #expect(try balance("pending", in: db) == 3_000)

        try draft(
            "foodBill", kind: "reclassification", from: "pending", to: "food", fen: 3_000, related: "transfer", in: db)
        try post("foodBill", in: db)
        try draft(
            "travelBill", kind: "reclassification", from: "pending", to: "travel", fen: 3_000, related: "transfer",
            in: db)
        try expectRejected("travelBill", in: db)
        #expect(try balance("pending", in: db) == 0)
        #expect(try balance("food", in: db) == 3_000)
        #expect(try balance("bank", in: db) == 7_000)

        try reverse("foodBill", in: db)
        #expect(try balance("pending", in: db) == 3_000)
        #expect(try balance("food", in: db) == 0)
        try post("travelBill", in: db)
        #expect(try balance("pending", in: db) == 0)
        #expect(try balance("travel", in: db) == 3_000)
        #expect(try balance("bank", in: db) == 7_000)
    }

    @Test func partialRefundsOffsetTheExpenseAndReversalsRestoreRefundCapacity() throws {
        let db = try fixture()
        try draft("meal", kind: "expense", from: "bank", to: "food", fen: 3_000, in: db)
        try post("meal", in: db)
        try draft("incomeRefund", kind: "refund", from: "income", to: "bank", fen: 600, related: "meal", in: db)
        try expectRejected("incomeRefund", in: db)
        try draft("wrongExpense", kind: "refund", from: "travel", to: "bank", fen: 600, related: "meal", in: db)
        try expectRejected("wrongExpense", in: db)
        try draft("first", kind: "refund", from: "food", to: "bank", fen: 600, related: "meal", in: db)
        try post("first", in: db)
        #expect(try balance("food", in: db) == 2_400)
        #expect(try balance("bank", in: db) == 7_600)

        try draft("over", kind: "refund", from: "food", to: "bank", fen: 2_401, related: "meal", in: db)
        try expectRejected("over", in: db)
        try draft("second", kind: "refund", from: "food", to: "bank", fen: 2_400, related: "meal", in: db)
        try post("second", in: db)
        try draft("retry", kind: "refund", from: "food", to: "bank", fen: 2_400, related: "meal", in: db)
        try expectRejected("retry", in: db)
        #expect(try balance("food", in: db) == 0)
        #expect(try balance("bank", in: db) == 10_000)
        #expect(try balance("income", in: db) == 0)

        try reverse("second", in: db)
        #expect(try balance("food", in: db) == 2_400)
        #expect(try balance("bank", in: db) == 7_600)
        try expectRejected("over", in: db)
        try post("retry", in: db)
        #expect(try balance("food", in: db) == 0)
        #expect(try balance("bank", in: db) == 10_000)
    }

    @Test func categoriesStayWithinTwoLevelsAndOneKind() throws {
        let db = try TestDatabase()
        try db.execute(
            """
            INSERT INTO categories(id,name,kind,parent_id) VALUES
              ('food','Food','expense',NULL), ('coffee','Coffee','expense','food'),
              ('other','Other','expense',NULL);
            """)
        for sql in [
            "INSERT INTO categories(id,name,kind,parent_id) VALUES ('latte','Latte','expense','coffee')",
            "INSERT INTO categories(id,name,kind,parent_id) VALUES ('pay','Pay','income','food')",
            "UPDATE categories SET parent_id='other' WHERE id='food'",
        ] {
            let error = #expect(throws: TestDatabase.Failure.self) { try db.execute(sql) }
            #expect(error?.code == SQLITE_CONSTRAINT, "\(sql)")
        }
        #expect(try db.integer("SELECT count(*) FROM categories") == 3)
        #expect(try db.text("SELECT parent_id FROM categories WHERE id='coffee'") == "food")
    }
}
