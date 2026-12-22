-- An open cash or credit reservation owns exactly one existing holds row.
-- A paid deposit has already moved to suspense and never owns a hold.
CREATE TABLE fund_items (
    id TEXT PRIMARY KEY REFERENCES operations(id),
    account_id TEXT NOT NULL REFERENCES accounts(id),
    kind TEXT NOT NULL CHECK(kind IN ('hold','preauthorization','expense','deposit','income','refund')),
    amount_minor INTEGER NOT NULL CHECK(amount_minor>0),
    merchant TEXT NOT NULL CHECK(length(trim(merchant)) BETWEEN 1 AND 80),
    started_at INTEGER NOT NULL,
    business_day TEXT NOT NULL CHECK(date(business_day,'+0 days') IS business_day),
    expected_on TEXT CHECK(expected_on>=business_day AND date(expected_on,'+0 days') IS expected_on),
    expense_id TEXT REFERENCES transactions(id),
    bill_id TEXT REFERENCES cash_commitments(id) CHECK(bill_id IS NULL OR kind='expense'),
    provider TEXT CHECK(provider IN ('alipay','wechat','unionPay','bank')),
    order_hash TEXT CHECK(order_hash IS NULL OR (length(order_hash)=64 AND kind<>'deposit')),
    CHECK((kind='refund')=(expense_id IS NOT NULL)),
    CHECK((provider IS NULL)=(order_hash IS NULL))
) STRICT;
CREATE INDEX fund_by_purchase ON fund_items(expense_id) WHERE expense_id IS NOT NULL;
CREATE INDEX fund_by_bill ON fund_items(bill_id) WHERE bill_id IS NOT NULL;
CREATE INDEX fund_by_reference ON fund_items(provider,order_hash) WHERE order_hash IS NOT NULL;

-- Earlier ledgers could contain active reservations without a tracking record.
-- Preserve the original holds and amounts, including their optional evidence.
UPDATE holds SET id='legacy.' || lower(hex(randomblob(16)))
WHERE ended_at IS NULL AND (length(trim(id))=0 OR id IN (SELECT id FROM operations));
INSERT INTO operations(id,actor,action,created_at)
SELECT id,'system','reconcile',unixepoch() FROM holds WHERE ended_at IS NULL;
INSERT INTO fund_items(id,account_id,kind,amount_minor,merchant,started_at,business_day)
SELECT id,account_id,'hold',amount_minor,'原有冻结',started_at,date(started_at,'unixepoch','localtime')
FROM holds WHERE ended_at IS NULL;

-- Each actual settlement belongs to at most one item, even when several
-- exports or notifications provide evidence for the same transaction.
CREATE TABLE fund_events (
    id TEXT PRIMARY KEY REFERENCES operations(id),
    item_id TEXT NOT NULL REFERENCES fund_items(id),
    action TEXT NOT NULL CHECK(action IN ('processing','released','failed','settled')),
    occurred_at INTEGER NOT NULL,
    business_day TEXT NOT NULL CHECK(date(business_day,'+0 days') IS business_day),
    amount_minor INTEGER NOT NULL CHECK(amount_minor>=0),
    transaction_id TEXT UNIQUE REFERENCES transactions(id),
    automatic INTEGER NOT NULL CHECK(automatic IN (0,1)),
    linked_existing INTEGER NOT NULL CHECK(linked_existing IN (0,1)),
    CHECK((action='settled')=(transaction_id IS NOT NULL)),
    CHECK((action='settled')=(amount_minor>0)),
    CHECK(action='settled' OR (automatic=0 AND linked_existing=0))
) STRICT;
CREATE INDEX fund_event_history ON fund_events(item_id);
CREATE UNIQUE INDEX fund_transition ON fund_events(item_id,action) WHERE action<>'settled';

CREATE VIEW v_fund_events AS
SELECT e.*, r.id IS NOT NULL AS reversed
FROM fund_events e LEFT JOIN transactions r
    ON r.kind='reversal' AND r.status='posted' AND r.related_id=e.transaction_id;

CREATE VIEW v_fund_progress AS
WITH totals AS (
    SELECT item_id, sum(CASE WHEN reversed=0 THEN amount_minor ELSE 0 END) AS settled,
           max(action IN ('released','failed')) AS closed,
           max(CASE WHEN reversed=0 THEN transaction_id END) AS settled_by
    FROM v_fund_events GROUP BY item_id
)
SELECT f.*, coalesce(t.settled,0) AS settled_minor, t.settled_by,
       coalesce(t.closed,0)=0 AND coalesce(t.settled,0) <
           CASE WHEN f.kind='refund' THEN f.amount_minor ELSE 1 END AS is_open
FROM fund_items f LEFT JOIN totals t ON t.item_id=f.id;

CREATE TRIGGER fund_event_guard BEFORE INSERT ON fund_events
BEGIN
    SELECT RAISE(ABORT,'invalid fund transition') WHERE NOT EXISTS (
        SELECT 1 FROM v_fund_progress f WHERE f.id=NEW.item_id AND f.is_open=1
        AND NEW.business_day>=f.business_day
        AND NEW.amount_minor<=f.amount_minor-f.settled_minor
        AND CASE NEW.action
            WHEN 'processing' THEN f.kind IN ('hold','preauthorization','refund') AND f.settled_minor=0
            WHEN 'failed' THEN f.kind='refund'
            WHEN 'released' THEN f.kind<>'refund'
            WHEN 'settled' THEN EXISTS (
                SELECT 1 FROM transactions t JOIN postings p ON p.transaction_id=t.id
                WHERE t.id=NEW.transaction_id AND t.status='posted' AND t.business_day>=f.business_day
                AND p.account_id=f.account_id AND t.kind=CASE WHEN f.kind IN ('income','refund')
                    THEN f.kind ELSE 'expense' END
                AND p.amount_minor=CASE WHEN t.kind='expense' THEN -NEW.amount_minor ELSE NEW.amount_minor END
                AND (f.kind<>'refund' OR t.related_id=f.expense_id)
                AND NOT EXISTS (SELECT 1 FROM transactions r
                    WHERE r.kind='reversal' AND r.status='posted' AND r.related_id=t.id)
            )
        END
    );
END;
CREATE TRIGGER fund_item_no_update BEFORE UPDATE ON fund_items
BEGIN SELECT RAISE(ABORT,'immutable fund'); END;
CREATE TRIGGER fund_item_no_delete BEFORE DELETE ON fund_items
BEGIN SELECT RAISE(ABORT,'retain fund'); END;
CREATE TRIGGER fund_event_no_update BEFORE UPDATE ON fund_events
BEGIN SELECT RAISE(ABORT,'immutable fund event'); END;
CREATE TRIGGER fund_event_no_delete BEFORE DELETE ON fund_events
BEGIN SELECT RAISE(ABORT,'retain fund event'); END;

PRAGMA user_version = 12;
