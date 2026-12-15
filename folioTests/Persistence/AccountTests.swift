import SQLite3
import Testing

@testable import folio

struct AccountTests {
    @Test(arguments: AccountKind.allCases)
    func onlyEligibleAccountsCanEnterAvailableCash(_ kind: AccountKind) throws {
        let db = try TestDatabase()
        try db.execute(
            """
            INSERT INTO accounts(id,name,kind,known_from) VALUES ('a','A','\(kind.rawValue)','2026-12-01')
            """)
        let include = "UPDATE accounts SET is_spendable=1 WHERE id='a'"
        if kind.canIncludeInCash {
            try db.execute(include)
            #expect(kind.role == .asset)
            #expect(try db.integer("SELECT cash_minor FROM v_available_cash") == 0)
        } else {
            let error = #expect(throws: TestDatabase.Failure.self) { try db.execute(include) }
            #expect(error?.code == SQLITE_CONSTRAINT)
            #expect(try db.integer("SELECT cash_minor IS NULL FROM v_available_cash") == 1)
        }
    }

    @Test func holdingsAndIncompleteBalancesAreNotSpendable() throws {
        let db = try TestDatabase()
        try db.execute(
            """
            INSERT INTO parties(id,name,kind) VALUES ('cafe','Cafe','merchant');
            INSERT INTO accounts(id,name,kind,known_from,is_spendable) VALUES
              ('b','Bank','bank','2026-12-01',1), ('w','Wallet','wallet','2026-12-01',1),
              ('f','Money fund','cash_fund',NULL,1), ('e','Equity','equity',NULL,0);
            INSERT INTO accounts(id,name,kind,known_from,restricted_to_id,expires_on)
              VALUES ('gift','Coupon card','stored_value','2026-12-01','cafe','2027-01-01');
            INSERT INTO operations(id,actor,action,created_at) VALUES ('op','user','record',1);
            INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at) VALUES
              ('open','op','opening','2026-12-01',1), ('topup','op','transfer','2026-12-02',2);
            INSERT INTO postings(id,transaction_id,account_id,amount_minor) VALUES
              ('1','open','b',50000),('2','open','w',2000),('3','open','e',-52000),
              ('4','topup','b',-10000),('5','topup','gift',10000);
            UPDATE transactions SET status='posted';
            INSERT INTO holds(id,account_id,amount_minor,started_at) VALUES
              ('h1','b',10000,3),('h2','b',250,4);
            """)
        #expect(try db.integer("SELECT unknown_count FROM v_available_cash") == 1)
        #expect(try db.integer("SELECT cash_minor IS NULL FROM v_available_cash") == 1)
        try db.execute("UPDATE accounts SET is_spendable=0 WHERE id='f'")
        let cash = "SELECT cash_minor FROM v_available_cash"
        #expect(try db.integer(cash) == 31_750)
        #expect(try db.integer("SELECT balance_minor FROM v_account_balances WHERE account_id='gift'") == 10_000)
        try db.execute("UPDATE holds SET ended_at=5 WHERE id='h1'")
        #expect(try db.integer(cash) == 41_750)
        #expect(try db.integer("SELECT count(*) FROM v_posted_lines WHERE account_kind='expense'") == 0)
    }
}
