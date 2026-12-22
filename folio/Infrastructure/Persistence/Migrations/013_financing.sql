-- A contract changes the repayment schedule. Only loan disbursements and
-- actual payments create journal entries. Reuse the original debt account for cards.
CREATE TABLE financing_contracts (
    id TEXT PRIMARY KEY REFERENCES debt_plans(id) REFERENCES operations(id),
    kind TEXT NOT NULL CHECK (kind IN ('purchase','statement','consumer','borrow','lend')),
    source_id TEXT REFERENCES operations(id),
    business_day TEXT NOT NULL CHECK (date(business_day,'+0 days') IS business_day),
    started_at INTEGER NOT NULL,
    cancelled_by TEXT UNIQUE REFERENCES operations(id),
    CHECK ((kind IN ('purchase','statement')) = (source_id IS NOT NULL)),
    CHECK (cancelled_by IS NULL OR cancelled_by <> id)
) STRICT;
CREATE UNIQUE INDEX one_financing_per_source ON financing_contracts(source_id) WHERE cancelled_by IS NULL;

-- An issued bill can contain several purchases and earlier part-payments.
-- Preserve the exact principal moved off each original due date for undo.
CREATE TABLE financing_sources (
    plan_id TEXT NOT NULL REFERENCES financing_contracts(id),
    source_id TEXT NOT NULL REFERENCES transactions(id),
    amount_minor INTEGER NOT NULL CHECK (amount_minor > 0),
    PRIMARY KEY (plan_id,source_id)
) STRICT;
CREATE INDEX financing_by_purchase ON financing_sources(source_id);

CREATE VIEW v_financed_sources AS
SELECT s.* FROM financing_sources s JOIN financing_contracts f ON f.id=s.plan_id
WHERE f.cancelled_by IS NULL;

CREATE TRIGGER financing_source_guard BEFORE INSERT ON financing_sources
WHEN EXISTS (SELECT 1 FROM v_financed_sources WHERE source_id=NEW.source_id)
 OR NOT EXISTS (
    SELECT 1 FROM financing_contracts f JOIN debt_plans d ON d.id=f.id
    JOIN installments i ON i.id=NEW.source_id JOIN debt_plans o ON o.id=i.plan_id
    JOIN transactions t ON t.id=o.origin_id
    WHERE f.id=NEW.plan_id AND f.cancelled_by IS NULL AND d.account_id=o.account_id
      AND o.id=i.id AND t.id=i.id AND t.status='posted' AND NEW.amount_minor<=i.principal_minor
      AND ((f.kind='purchase' AND t.kind='expense' AND i.statement_id IS NULL AND f.source_id=i.id)
        OR (f.kind='statement' AND f.source_id=i.statement_id))
 )
BEGIN
    SELECT RAISE(ABORT, 'invalid financing source');
END;

CREATE TABLE financing_payments (
    id TEXT PRIMARY KEY REFERENCES transactions(id),
    plan_id TEXT NOT NULL REFERENCES financing_contracts(id),
    mode TEXT NOT NULL CHECK (mode IN ('scheduled','principal','payoff'))
) STRICT;
CREATE INDEX payments_by_contract ON financing_payments(plan_id);

-- The issuer may waive the last charges after refunding every fen of principal.
-- No journal entry is warranted when no cash moves.
CREATE TABLE financing_waivers (
    id TEXT PRIMARY KEY REFERENCES operations(id),
    plan_id TEXT NOT NULL REFERENCES financing_contracts(id),
    business_day TEXT NOT NULL CHECK (date(business_day,'+0 days') IS business_day),
    occurred_at INTEGER NOT NULL
) STRICT;

-- Tie a refund to the exact unpaid principal it relieved. A later purchase
-- must not steal that credit and reopen a settled contract.
CREATE TABLE financing_returns (
    refund_id TEXT NOT NULL REFERENCES transactions(id),
    installment_id TEXT NOT NULL REFERENCES installments(id),
    amount_minor INTEGER NOT NULL CHECK (amount_minor>0),
    PRIMARY KEY (refund_id,installment_id)
) STRICT;
CREATE VIEW v_financing_returns AS
SELECT r.*, t.related_id AS purchase_id, t.business_day, t.occurred_at, d.account_id, d.id AS plan_id
FROM financing_returns r JOIN transactions t ON t.id=r.refund_id
JOIN installments i ON i.id=r.installment_id JOIN debt_plans d ON d.id=i.plan_id
JOIN financing_contracts f ON f.id=d.id
WHERE f.cancelled_by IS NULL AND t.kind='refund' AND t.status='posted'
  AND NOT EXISTS (SELECT 1 FROM transactions u WHERE u.related_id=t.id AND u.kind='reversal' AND u.status='posted');

-- One row per real cash movement, including the original expense-free loan
-- disbursement. Read amounts from immutable postings, even for reversed history.
CREATE VIEW v_financing_movements AS
SELECT f.id AS transaction_id, f.id AS plan_id, f.kind, d.account_id, d.name,
       d.pay_from_id AS cash_id, abs(p.amount_minor) AS principal_minor, 0 AS interest_minor, 0 AS fee_minor
FROM financing_contracts f JOIN debt_plans d ON d.id=f.id
JOIN postings p ON p.transaction_id=f.id AND p.account_id=d.pay_from_id
WHERE f.kind IN ('consumer','borrow','lend')
UNION ALL
SELECT m.id, f.id, f.kind, d.account_id, d.name,
       max(p.account_id) FILTER (WHERE p.component IS NULL),
       coalesce(sum(abs(p.amount_minor)) FILTER (WHERE p.component='principal'),0),
       coalesce(sum(abs(p.amount_minor)) FILTER (WHERE p.component='interest'),0),
       coalesce(sum(abs(p.amount_minor)) FILTER (WHERE p.component='fee'),0)
FROM financing_payments m JOIN financing_contracts f ON f.id=m.plan_id
JOIN debt_plans d ON d.id=f.id JOIN postings p ON p.transaction_id=m.id
GROUP BY m.id;

-- Remove the principal from the original schedule and include it once on the
-- new one. Refunds and balance credits can offset card principal, never charges.
DROP VIEW v_debt_coverage;
DROP VIEW v_payable_installments;
CREATE VIEW v_payable_installments AS
WITH transferred AS (
    SELECT source_id, sum(amount_minor) AS amount FROM v_financed_sources GROUP BY source_id
), returns AS (
    SELECT purchase_id AS id, amount_minor AS delta FROM v_financing_returns
    UNION ALL
    SELECT installment_id,-amount_minor FROM v_financing_returns
), positions AS (
    SELECT b.*, t.business_day, t.occurred_at, t.rowid AS entry_order,
           a.kind IN ('credit_card','pay_later') AS on_card, (fc.id IS NOT NULL) AS financed,
           coalesce(x.amount,0) AS financed_minor,
           coalesce(f.refunded_minor,0) AS refunded_minor, coalesce(c.credit_minor,0) AS credit_minor,
           b.principal_minor - coalesce(x.amount,0) - coalesce(f.refunded_minor,0) + coalesce(r.amount,0) -
             CASE WHEN t.kind='adjustment' AND EXISTS (
                 SELECT 1 FROM transactions u WHERE u.kind='reversal' AND u.status='posted' AND u.related_id=t.id
             ) THEN i.principal_minor ELSE 0 END AS net_minor
    FROM v_installment_balances b JOIN installments i ON i.id=b.installment_id
    JOIN accounts a ON a.id=b.account_id JOIN debt_plans d ON d.id=b.plan_id
    LEFT JOIN transactions t ON t.id=d.origin_id
    LEFT JOIN financing_contracts fc ON fc.id=b.plan_id
    LEFT JOIN transferred x ON x.source_id=b.installment_id
    LEFT JOIN (SELECT id,sum(delta) AS amount FROM returns GROUP BY id) r ON r.id=b.installment_id
    LEFT JOIN (
        SELECT purchase_id, account_id, sum(amount_minor) AS refunded_minor
        FROM v_credit_returns GROUP BY purchase_id,account_id
    ) f ON f.purchase_id=b.installment_id AND f.account_id=b.account_id
    LEFT JOIN (
        SELECT account_id,sum(amount_minor) AS credit_minor FROM v_credit_offsets GROUP BY account_id
    ) c ON c.account_id=b.account_id
    WHERE fc.cancelled_by IS NULL
), offsets AS (
    SELECT *,
           sum(min(0,net_minor)) OVER (PARTITION BY account_id) - credit_minor AS surplus_delta,
           sum(max(0,net_minor)) OVER (PARTITION BY account_id
               ORDER BY financed,business_day,occurred_at,entry_order,due_on,plan_id,sequence
               ROWS UNBOUNDED PRECEDING) AS running_due
    FROM positions
)
SELECT installment_id, plan_id, account_id, sequence, due_on, statement_id, direction,
       CASE WHEN on_card THEN max(0,min(net_minor,running_due+surplus_delta))
            ELSE principal_minor END AS principal_minor,
       interest_minor, fee_minor, principal_minor AS before_refunds_minor, net_minor, refunded_minor, financed_minor
FROM offsets;

CREATE VIEW v_debt_coverage AS
WITH scheduled AS (
    SELECT account_id,sum(net_minor) AS amount FROM v_payable_installments GROUP BY account_id
), credits AS (
    SELECT account_id,sum(amount_minor) AS amount FROM v_credit_offsets GROUP BY account_id
)
SELECT b.account_id, b.kind, b.balance_minor, coalesce(s.amount,0)-coalesce(c.amount,0) AS scheduled_minor,
       b.balance_minor - (coalesce(s.amount,0)-coalesce(c.amount,0)) AS difference_minor
FROM v_account_balances b LEFT JOIN scheduled s ON s.account_id=b.account_id
LEFT JOIN credits c ON c.account_id=b.account_id
WHERE b.kind IN ('credit_card','pay_later','consumer_loan','personal_payable','receivable');

PRAGMA user_version = 13;
