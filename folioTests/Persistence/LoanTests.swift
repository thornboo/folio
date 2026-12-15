import SQLite3
import Testing

@testable import folio

struct LoanTests {
    @Test(arguments: [AccountKind.personalPayable, .consumerLoan, .receivable])
    func principalIsSeparateFromIncomeAndExpense(_ kind: AccountKind) throws {
        let db = try TestDatabase()
        let lending = kind == .receivable
        let sign = lending ? -1 : 1
        let due = kind == .consumerLoan ? "'2027-01-01'" : "NULL"
        let party = kind == .consumerLoan ? "'lender'" : "'person'"
        try db.execute(
            """
            INSERT INTO accounts(id,name,kind,known_from,is_spendable) VALUES
              ('bank','Bank','bank','2026-12-01',1),('ledger','Contract','\(kind.rawValue)','2026-12-01',0),
              ('finance','Interest','\(lending ? "income" : "expense")',NULL,0),('seed','Equity','equity',NULL,0);
            INSERT INTO parties(id,name,kind) VALUES ('person','Friend','person'),('lender','Lender','institution');
            INSERT INTO operations(id,actor,action,created_at) VALUES ('op','user','record',1);
            INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at) VALUES
              ('open','op','opening','2026-12-01',1),('loan','op','\(lending ? "loan_out" : "loan_draw")','2026-12-02',2);
            INSERT INTO postings(id,transaction_id,account_id,amount_minor) VALUES
              ('a','open','bank',100000),('b','open','seed',-100000),
              ('c','loan','bank',\(sign * 20_000)),('d','loan','ledger',\(-sign * 20_000));
            UPDATE transactions SET status='posted';
            INSERT INTO debt_plans(id,account_id,counterparty_id,name,origin_id,reserve_mode,remind_days_before)
              VALUES ('plan','ledger',\(party),'Loan','loan','current_period',2);
            INSERT INTO installments(id,plan_id,sequence,due_on,principal_minor,interest_minor)
              VALUES ('period','plan',1,\(due),20000,300);
            """)
        let cash = "SELECT cash_minor FROM v_available_cash"
        #expect(try db.integer(cash) == (lending ? 80_000 : 120_000))
        #expect(try db.integer("SELECT balance_minor FROM v_account_balances WHERE account_id='finance'") == 0)
        if lending {
            let invalid = #expect(throws: TestDatabase.Failure.self) {
                try db.execute(
                    """
                    INSERT INTO reserve_events(id,operation_id,purpose,plan_id,amount_minor)
                      VALUES ('invalid','op','debt','plan',100)
                    """)
            }
            #expect(invalid?.code == SQLITE_CONSTRAINT)
        }
        try db.execute(
            """
            INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at)
              VALUES ('partial','op','\(lending ? "collection" : "repayment")','2026-12-15',3);
            INSERT INTO postings(id,transaction_id,account_id,amount_minor,installment_id,component) VALUES
              ('p','partial','ledger',\(sign * 5_000),'period','principal'),
              ('i','partial','finance',\(sign * 100),'period','interest'),
              ('bank','partial','bank',\(-sign * 5_100),NULL,NULL);
            UPDATE transactions SET status='posted' WHERE id='partial';
            """)
        #expect(try db.integer(cash) == (lending ? 85_100 : 114_900))
        #expect(try db.integer("SELECT difference_minor FROM v_debt_coverage") == 0)
        #expect(try db.integer("SELECT balance_minor FROM v_account_balances WHERE account_id='finance'") == 100)
        #expect(try db.integer("SELECT principal_minor FROM v_installment_balances") == 15_000)
        #expect(try db.integer("SELECT interest_minor FROM v_installment_balances") == 200)
        #expect(try db.text("SELECT direction FROM v_installment_balances") == (lending ? "in" : "out"))
    }

    @Test func aPersonalLoanMustIdentifyThePerson() throws {
        let db = try TestDatabase()
        try db.execute(
            """
            INSERT INTO accounts(id,name,kind) VALUES ('loan','Owed','personal_payable');
            INSERT INTO parties(id,name,kind) VALUES ('shop','Shop','merchant');
            """)
        for party in ["NULL", "'shop'"] {
            let invalid = #expect(throws: TestDatabase.Failure.self) {
                try db.execute(
                    """
                    INSERT INTO debt_plans(id,account_id,counterparty_id,name,reserve_mode)
                      VALUES ('x','loan',\(party),'Loan','full_principal')
                    """)
            }
            #expect(invalid?.code == SQLITE_CONSTRAINT)
        }
    }
}
