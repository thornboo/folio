import SQLite3
import Testing

struct ImportAndReserveTests {
    private func reject(_ sql: String, in db: TestDatabase) {
        let error = #expect(throws: TestDatabase.Failure.self) { try db.execute(sql) }
        #expect(error?.code == SQLITE_CONSTRAINT, "\(sql)")
    }

    private let source = """
        INSERT INTO source_events(id,provider,source_scope,event_type,external_id,received_at,amount_minor,state,conflicts_with)
        VALUES
        """
    private let payment = "('paid','alipay','me','payment','42',1,1680,'accepted',NULL)"

    @Test func reliableIdentityIsScopedAndConflictsPreserveBothAmounts() throws {
        let db = try TestDatabase()
        try db.execute(source + payment)
        reject(source + "('retry','alipay','me','payment','42',2,1680,'pending',NULL)", in: db)
        reject("UPDATE source_events SET amount_minor=1700 WHERE id='paid'", in: db)
        reject(
            """
            INSERT OR REPLACE INTO source_events(id,provider,source_scope,event_type,external_id,received_at,amount_minor)
            VALUES ('other','alipay','me','payment','42',2,1700)
            """, in: db)
        try db.execute(
            source + """
                ('changed','alipay','me','payment','42',2,1700,'conflict','paid'),
                ('bank','bank','me','payment','42',1,1680,'accepted',NULL),
                ('other-user','alipay','family','payment','42',1,1680,'pending',NULL),
                ('refund','alipay','me','refund','42',1,1680,'pending',NULL),
                ('a','alipay','me','payment',NULL,1,1680,'pending',NULL),
                ('b','alipay','me','payment',NULL,1,1680,'pending',NULL)
                """)
        #expect(try db.integer("SELECT amount_minor FROM source_events WHERE id='paid'") == 1680)
        #expect(try db.integer("SELECT amount_minor FROM source_events WHERE conflicts_with='paid'") == 1700)
        #expect(try db.integer("SELECT count(*) FROM source_events") == 7)
    }

    @Test func sourcesCanConvergeButEachHasOnlyOneActiveLink() throws {
        let db = try TestDatabase()
        try db.execute(
            source + payment + """
                ,('debit','bank','me','debit','77',1,1680,'accepted',NULL),
                 ('changed','alipay','me','payment','42',2,1700,'conflict','paid')
                """)
        try db.execute(
            """
            INSERT INTO accounts(id,name,kind) VALUES ('cash','Bank','bank'),('food','Coffee','expense');
            INSERT INTO operations(id,actor,action,created_at) VALUES
              ('a','user','record',1),('b','user','record',2),('match','user','match',3),
              ('unlink','user','undo',4),('rematch','user','match',5);
            INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at) VALUES
              ('t1','a','expense','2026-12-15',1),('t2','b','expense','2026-12-15',2);
            INSERT INTO postings(id,transaction_id,account_id,amount_minor) VALUES
              ('a1','t1','food',1680),('a2','t1','cash',-1680),('b1','t2','food',1680),('b2','t2','cash',-1680);
            UPDATE transactions SET status='posted' WHERE id='t1';
            """)
        let link = "INSERT INTO source_links(id,event_id,transaction_id,operation_id) VALUES "
        reject(link + "('draft','paid','t2','match')", in: db)
        reject(link + "('conflict','changed','t1','match')", in: db)
        try db.execute(link + "('l1','paid','t1','match'),('l2','debit','t1','match')")
        #expect(try db.integer("SELECT balance_minor FROM v_account_balances WHERE account_id='food'") == 1680)
        try db.execute("UPDATE transactions SET status='posted' WHERE id='t2'")
        let rematch = link + "('l3','paid','t2','rematch')"
        reject(rematch, in: db)
        reject("UPDATE source_links SET transaction_id='t2' WHERE id='l1'", in: db)
        reject("DELETE FROM source_links WHERE id='l1'", in: db)
        try db.execute("UPDATE source_links SET unlinked_by='unlink' WHERE id='l1'")
        try db.execute(rematch)
        #expect(try db.integer("SELECT count(*) FROM source_links WHERE unlinked_by IS NULL") == 2)
        #expect(try db.integer("SELECT count(*) FROM source_links WHERE event_id='paid'") == 2)
    }

    private let reserve = "INSERT INTO reserve_events(id,operation_id,purpose,goal_id,amount_minor,cycle_start) VALUES "
    private let operation = "INSERT INTO operations(id,actor,action,created_at,grant_id) VALUES "
    private let remaining = "SELECT reserved_minor FROM v_reserves WHERE goal_id='bike'"

    private func wishes() throws -> TestDatabase {
        let db = try TestDatabase()
        try db.execute(
            """
            INSERT INTO goals(id,name,target_minor,priority,status) VALUES
              ('bike','Bike',2000,'low','saving'),('trip','Trip',2000,'low','saving');
            INSERT INTO operations(id,actor,action,created_at) VALUES ('fund','user','reserve',1);
            INSERT INTO reserve_events(id,operation_id,purpose,goal_id,amount_minor) VALUES
              ('bike-fund','fund','goal','bike',2000),('trip-fund','fund','goal','trip',2000);
            INSERT INTO grants(id,action,goal_id,max_per_action_minor,max_per_cycle_minor,granted_at)
              VALUES ('g','release','bike',500,700,2);
            INSERT INTO operations(id,actor,action,created_at,grant_id) VALUES
              ('r1','agent','release',3,'g'),('r2','agent','release',4,'g'),('r3','agent','release',5,'g');
            """)
        return db
    }

    @Test func releaseNeedsExplicitScopeCycleAndLowPriority() throws {
        let db = try wishes()
        reject(operation + "('missing','agent','release',3,NULL)", in: db)
        reject(operation + "('wrong','agent','reserve',3,'g')", in: db)
        reject(reserve + "('x','r1','goal','trip',-500,'2026-12-01')", in: db)
        reject(reserve + "('x','r1','goal','bike',-500,NULL)", in: db)
        try db.execute("UPDATE goals SET priority='normal' WHERE id='bike'")
        reject(reserve + "('x','r1','goal','bike',-500,'2026-12-01')", in: db)
        #expect(try db.integer(remaining) == 2000)
    }

    @Test func aReleaseGrantCannotPostAnExpense() throws {
        let db = try wishes()
        try db.execute(
            """
            INSERT INTO accounts(id,name,kind) VALUES ('cash','Cash','cash'),('food','Coffee','expense');
            INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at)
              VALUES ('sale','r1','expense','2026-12-15',3);
            INSERT INTO postings(id,transaction_id,account_id,amount_minor) VALUES
              ('a','sale','cash',-500),('b','sale','food',500);
            """)
        reject("UPDATE transactions SET status='posted' WHERE id='sale'", in: db)
        #expect(try db.integer("SELECT count(*) FROM v_posted_lines") == 0)
    }

    @Test func perActionAndCycleLimitsAreInclusiveAndResetEachCycle() throws {
        let db = try wishes()
        reject(reserve + "('a','r1','goal','bike',-501,'2026-12-01')", in: db)
        try db.execute(reserve + "('a','r1','goal','bike',-500,'2026-12-01')")
        reject(reserve + "('retry','r1','goal','bike',-1,'2026-12-01')", in: db)
        reject(reserve + "('b','r2','goal','bike',-201,'2026-12-01')", in: db)
        try db.execute(reserve + "('b','r2','goal','bike',-200,'2026-12-01')")
        reject(reserve + "('c','r3','goal','bike',-1,'2026-12-01')", in: db)
        try db.execute(reserve + "('c','r3','goal','bike',-500,'2027-01-01')")
        #expect(try db.integer(remaining) == 800)
        #expect(try db.integer("SELECT count(*) FROM postings") == 0)
    }

    @Test func revocationBlocksQueuedAndNewCommandsAndCannotBeReplaced() throws {
        let db = try wishes()
        try db.execute("UPDATE grants SET revoked_at=6 WHERE id='g'")
        reject("UPDATE grants SET revoked_at=NULL WHERE id='g'", in: db)
        reject(
            """
            INSERT OR REPLACE INTO grants(id,action,goal_id,max_per_action_minor,max_per_cycle_minor,granted_at)
            VALUES ('g','release','bike',1000,1500,2)
            """, in: db)
        reject(operation + "('new','agent','release',7,'g')", in: db)
        reject(reserve + "('a','r1','goal','bike',-1,'2026-12-01')", in: db)
        #expect(try db.integer(remaining) == 2000)
    }

    @Test func evenManualReservationsCannotExceedTargetOrReleaseMoreThanSaved() throws {
        let db = try wishes()
        try db.execute(operation + "('add','user','reserve',6,NULL),('take','user','release',7,NULL)")
        reject("UPDATE goals SET target_minor=1999 WHERE id='bike'", in: db)
        reject("UPDATE goals SET status='cancelled' WHERE id='bike'", in: db)
        reject(
            """
            INSERT OR REPLACE INTO goals(id,name,target_minor,priority,status)
            VALUES ('bike','Bike',1,'low','cancelled')
            """, in: db)
        reject(reserve + "('a','add','goal','bike',1,NULL)", in: db)
        reject(reserve + "('b','take','goal','bike',-2001,NULL)", in: db)
        try db.execute(reserve + "('b','take','goal','bike',-2000,NULL)")
        reject("UPDATE reserve_events SET amount_minor=-1 WHERE id='b'", in: db)
        reject("DELETE FROM reserve_events WHERE id='b'", in: db)
        #expect(try db.integer(remaining) == 0)
    }
}
