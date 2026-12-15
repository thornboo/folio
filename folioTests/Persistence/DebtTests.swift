import SQLite3
import Testing

@testable import folio

struct DebtTests {
    /// A ¥100 purchase charged to credit. The first period also carries ¥3 interest and ¥1 fee.
    private func purchase() throws -> TestDatabase {
        let db = try TestDatabase()
        try db.execute(
            """
            INSERT INTO accounts(id,name,kind,known_from,is_spendable) VALUES
              ('bank','Bank','bank','2026-12-01',1), ('card','Credit','credit_card','2026-12-01',0),
              ('other','Other','pay_later','2026-12-01',0), ('equity','Opening','equity',NULL,0),
              ('expense','Shop','expense',NULL,0), ('cost','Financing','expense',NULL,0);
            INSERT INTO operations(id,actor,action,created_at) VALUES
              ('book','user','record',1), ('pay','user','record',2), ('undo','user','undo',3);
            INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at) VALUES
              ('seed','book','opening','2026-12-01',1), ('buy','book','expense','2026-12-02',2);
            INSERT INTO postings(id,transaction_id,account_id,amount_minor) VALUES
              ('1','seed','bank',100000), ('2','seed','equity',-100000),
              ('3','buy','expense',10000), ('4','buy','card',-10000);
            UPDATE transactions SET status='posted';
            INSERT INTO credit_profiles(account_id,credit_limit_minor,statement_day,payment_day,pay_from_id)
              VALUES ('card',500000,10,20,'bank'), ('other',800000,11,21,'bank');
            INSERT INTO credit_statements(id,account_id,closes_on,due_on,reported_minor) VALUES
              ('bill','card','2026-12-10','2026-12-20',5400),
              ('foreign','other','2026-12-11','2026-12-21',0);
            INSERT INTO debt_plans(id,account_id,name,origin_id,reserve_mode,reserve_periods)
              VALUES ('plan','card','Laptop','buy','next_periods',2);
            INSERT INTO installments(id,plan_id,sequence,due_on,statement_id,principal_minor,interest_minor,fee_minor)
              VALUES ('i1','plan',1,'2026-12-20','bill',5000,300,100),
                     ('i2','plan',2,'2027-01-20',NULL,5000,0,0);
            """)
        return db
    }

    private let difference = "SELECT difference_minor FROM v_debt_coverage WHERE account_id='card'"
    private let cash = "SELECT cash_minor FROM v_available_cash"
    private let charges = "SELECT balance_minor FROM v_account_balances WHERE account_id='cost'"

    private func snapshot(_ db: TestDatabase) throws -> SpendingPlan.Projection {
        #expect(try db.integer(difference) == 0)
        let payments = try (1...2).map { n in
            let query = " FROM v_installment_balances WHERE plan_id='plan' AND sequence=\(n) AND direction='out'"
            return SpendingPlan.Installment(
                sequence: n, dueInWindow: try db.integer("SELECT due_on < '2027-01-10'" + query) == 1,
                principalFen: try db.integer("SELECT principal_minor" + query),
                interestFen: try db.integer("SELECT interest_minor" + query),
                feeFen: try db.integer("SELECT fee_minor" + query)
            )
        }
        let count = try db.integer(
            "SELECT reserve_periods FROM debt_plans WHERE id='plan' AND reserve_mode='next_periods'")
        let saved = try db.integer("SELECT COALESCE(sum(reserved_minor),0) FROM v_reserves WHERE plan_id='plan'")
        let credit = SpendingPlan.Debt(
            id: "plan", policy: .nextPeriods(Int(count)), installments: payments, earmarkedFen: saved)
        return try SpendingPlan(cashFen: db.integer(cash), fixedPaymentsFen: 0, debts: [credit]).project()
    }

    private let pay = """
        INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at)
          VALUES ('payment','pay','repayment','2026-12-15',3);
        INSERT INTO postings(id,transaction_id,account_id,amount_minor,installment_id,component) VALUES
        """
    private let post = "UPDATE transactions SET status='posted' WHERE id='payment'"

    @Test func onePaymentCanSettleMultiplePeriodsWithoutCountingThePurchaseAgain() throws {
        let db = try purchase()
        try db.execute(
            """
            INSERT INTO reserve_events(id,operation_id,purpose,plan_id,amount_minor)
              VALUES ('fund','book','debt','plan',6000);
            """)
        let before = try snapshot(db)
        #expect(before.dueFen == 5_400)
        #expect(before.projectedCashFen == 94_600)
        #expect(before.discretionaryFen == 89_600)
        try db.execute(
            "BEGIN; " + pay + """
                ('p1','payment','card',5000,'i1','principal'), ('p2','payment','cost',300,'i1','interest'),
                ('p3','payment','cost',100,'i1','fee'), ('p4','payment','card',1500,'i2','principal'),
                ('p5','payment','bank',-6900,NULL,NULL);
                """ + post + """
                    ; INSERT INTO reserve_events(id,operation_id,purpose,plan_id,amount_minor,transaction_id)
                       VALUES ('use','pay','debt','plan',-6000,'payment');
                    COMMIT;
                    """)
        let after = try snapshot(db)
        #expect(after.outstandingPrincipalFen == 3_500)
        #expect(after.dueFen == 0)
        #expect(after.projectedCashFen == 93_100)
        #expect(after.discretionaryFen == before.discretionaryFen)
        #expect(try db.integer(charges) == 400)
        #expect(try db.integer("SELECT balance_minor FROM v_account_balances WHERE account_id='expense'") == 10_000)

        try db.execute(
            """
            BEGIN;
            INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at,related_id)
              VALUES ('revert','undo','reversal','2026-12-15',4,'payment');
            INSERT INTO postings(id,transaction_id,account_id,amount_minor,installment_id,component,reverses_id)
              SELECT 'r'||id,'revert',account_id,-amount_minor,installment_id,component,id
              FROM postings WHERE transaction_id='payment';
            UPDATE transactions SET status='posted' WHERE id='revert';
            INSERT INTO reserve_events(id,operation_id,purpose,plan_id,amount_minor,transaction_id)
              VALUES ('restore','undo','debt','plan',6000,'revert');
            COMMIT;
            """)
        let restored = try snapshot(db)
        #expect(restored.dueFen == before.dueFen)
        #expect(restored.discretionaryFen == before.discretionaryFen)
        #expect(try db.integer("SELECT reserved_minor FROM v_reserves WHERE plan_id='plan'") == 6_000)
        #expect(try db.integer(cash) == 100_000)
        #expect(try db.integer(charges) == 0)
    }

    @Test func earlyPayoffPreservesOriginalChargesAfterAPartialPayment() throws {
        let db = try purchase()
        try db.execute(
            pay + """
                ('p1','payment','card',1000,'i1','principal'), ('p2','payment','cost',100,'i1','interest'),
                ('p3','payment','bank',-1100,NULL,NULL);
                """ + post)
        try db.execute("INSERT INTO operations(id,actor,action,created_at) VALUES ('close','user','plan',4)")
        let adjustment =
            "INSERT INTO installment_adjustments(id,operation_id,installment_id,component,amount_minor,reason) VALUES "
        let excess = #expect(throws: TestDatabase.Failure.self) {
            try db.execute(adjustment + "('extra','close','i1','interest',-201,'Over waiver')")
        }
        #expect(excess?.code == SQLITE_CONSTRAINT)
        try db.execute(
            "BEGIN; " + adjustment + """
                ('waiver','close','i1','interest',-200,'Interest waived'),
                ('charge','close','i1','fee',50,'Early payoff fee');
                INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at)
                  VALUES ('finish','close','repayment','2026-12-16',4);
                INSERT INTO postings(id,transaction_id,account_id,amount_minor,installment_id,component) VALUES
                  ('f1','finish','card',4000,'i1','principal'),('f2','finish','card',5000,'i2','principal'),
                  ('f3','finish','cost',150,'i1','fee'), ('f4','finish','bank',-9150,NULL,NULL);
                UPDATE transactions SET status='posted' WHERE id='finish';
                COMMIT;
                """)
        let after = try snapshot(db)
        #expect(after.dueFen == 0)
        #expect(after.outstandingPrincipalFen == 0)
        #expect(after.discretionaryFen == 89_750)
        #expect(try db.integer(charges) == 250)
        #expect(try db.integer("SELECT interest_minor FROM installments WHERE id='i1'") == 300)
        let deletion = #expect(throws: TestDatabase.Failure.self) {
            try db.execute("DELETE FROM installment_adjustments WHERE id='waiver'")
        }
        #expect(deletion?.code == SQLITE_CONSTRAINT)
    }

    @Test func overpaymentWrongAccountAndMisclassifiedFeesAreRejected() throws {
        let db = try purchase()
        try db.execute(
            pay + """
                ('p','payment','card',3000,'i1','principal'), ('q','payment','card',2001,'i1','principal'),
                ('b','payment','bank',-5001,NULL,NULL)
                """)
        for edit in [
            "UPDATE postings SET amount_minor=2001 WHERE id='q'",
            "UPDATE postings SET account_id='other' WHERE id='q'",
            "UPDATE postings SET account_id='card',component='fee' WHERE id='q'",
            "UPDATE postings SET account_id='cost',component='interest' WHERE id='q'",
        ] {
            try db.execute(edit)
            let failure = #expect(throws: TestDatabase.Failure.self) { try db.execute(post) }
            #expect(failure?.code == SQLITE_CONSTRAINT)
            #expect(try db.integer(cash) == 100_000)
        }
    }

    @Test func reconciliationDetectsGapsAndProtectsSettledHistory() throws {
        let db = try purchase()
        try db.execute("UPDATE installments SET principal_minor=4800 WHERE id='i2'")
        #expect(try db.integer(difference) == 200)
        try db.execute("UPDATE installments SET principal_minor=5000 WHERE id='i2'")
        try db.execute(
            pay + "('a','payment','card',1000,'i1','principal'),('b','payment','bank',-1000,NULL,NULL);" + post)
        for sql in [
            "UPDATE installments SET statement_id='foreign' WHERE id='i2'",
            "UPDATE installments SET principal_minor=100 WHERE id='i1'",
            "INSERT OR REPLACE INTO installments(id,plan_id,sequence,due_on,principal_minor) VALUES ('i1','plan',1,'2026-12-20',1)",
            "INSERT OR REPLACE INTO debt_plans(id,account_id,name,reserve_mode) VALUES ('plan','other','Other','current_period')",
        ] {
            let failure = #expect(throws: TestDatabase.Failure.self) { try db.execute(sql) }
            #expect(failure?.code == SQLITE_CONSTRAINT)
        }
        #expect(try db.integer(difference) == 0)
        #expect(try db.integer("SELECT principal_minor FROM v_installment_balances WHERE installment_id='i1'") == 4_000)
    }
}
