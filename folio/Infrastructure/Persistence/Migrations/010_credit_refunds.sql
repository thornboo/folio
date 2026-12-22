-- A statement records the amount agreed at closing. Later refunds (or undoing
-- an earlier refund) change what is due, never the amount originally reported.
-- Older statements were always issued for the full principal.
ALTER TABLE installments ADD COLUMN issued_minor INTEGER
    CHECK (issued_minor IS NULL OR (statement_id IS NOT NULL AND issued_minor BETWEEN 1 AND principal_minor));

-- A return credited to a card must point back to that very card's purchase.
-- validate_refund still enforces the original expense and cumulative amount.
CREATE TRIGGER credit_refund_guard BEFORE UPDATE OF status ON transactions
WHEN NEW.kind='refund' AND NEW.status='posted' AND (
    EXISTS (SELECT 1 FROM postings p JOIN accounts a ON a.id=p.account_id
            WHERE p.transaction_id IN (NEW.id,NEW.related_id) AND a.kind IN ('credit_card','pay_later'))
    AND NOT EXISTS (
        SELECT 1 FROM postings returned JOIN postings purchase ON purchase.account_id=returned.account_id
        JOIN accounts a ON a.id=returned.account_id
        JOIN transactions t ON t.id=purchase.transaction_id
        JOIN installments i ON i.id=t.id AND i.plan_id=t.id
        WHERE returned.transaction_id=NEW.id AND returned.amount_minor>0
          AND (SELECT count(*) FROM postings WHERE transaction_id=NEW.id)=2
          AND t.id=NEW.related_id AND t.kind='expense' AND t.status='posted' AND purchase.amount_minor<0
          AND a.kind IN ('credit_card','pay_later') AND t.business_day<=NEW.business_day
          AND NOT EXISTS (SELECT 1 FROM transactions r WHERE r.related_id=t.id AND r.kind='reversal' AND r.status='posted')
    )
)
BEGIN
    SELECT RAISE(ABORT, 'refund must return to the original credit account');
END;

CREATE VIEW v_credit_returns AS
SELECT f.related_id AS purchase_id, p.account_id, p.amount_minor, f.business_day, f.occurred_at
FROM transactions f JOIN postings p ON p.transaction_id=f.id
JOIN accounts a ON a.id=p.account_id
WHERE f.status='posted' AND f.kind='refund' AND p.amount_minor>0 AND a.kind IN ('credit_card','pay_later')
  AND NOT EXISTS (SELECT 1 FROM transactions r WHERE r.related_id=f.id AND r.kind='reversal' AND r.status='posted');

-- Keep actual payment allocations and reserves intact, even when a paid
-- purchase is refunded. Only the remaining obligation changes. Offset any
-- surplus against other purchases on this card in stable purchase order.
-- Assigning an item to a statement must not move an offset to a different item.
CREATE VIEW v_payable_installments AS
WITH positions AS (
    SELECT b.*, t.business_day, t.occurred_at, t.rowid AS entry_order,
           (a.kind IN ('credit_card','pay_later') AND b.plan_id=b.installment_id AND d.origin_id=b.plan_id) AS ordinary,
           b.principal_minor - coalesce(f.refunded_minor,0) AS net_minor
    FROM v_installment_balances b
    JOIN accounts a ON a.id=b.account_id JOIN debt_plans d ON d.id=b.plan_id
    LEFT JOIN transactions t ON t.id=d.origin_id
    LEFT JOIN (
        SELECT purchase_id, account_id, sum(amount_minor) AS refunded_minor
        FROM v_credit_returns GROUP BY purchase_id,account_id
    ) f ON f.purchase_id=b.installment_id AND f.account_id=b.account_id
), offsets AS (
    SELECT *,
           sum(min(0,net_minor)) OVER (PARTITION BY account_id,ordinary) AS surplus_delta,
           sum(max(0,net_minor)) OVER (PARTITION BY account_id,ordinary
               ORDER BY business_day,occurred_at,entry_order,installment_id ROWS UNBOUNDED PRECEDING) AS running_due
    FROM positions
)
SELECT installment_id, plan_id, account_id, sequence, due_on, statement_id, direction,
       CASE WHEN ordinary THEN max(0,min(net_minor,running_due+surplus_delta))
            ELSE principal_minor END AS principal_minor,
       interest_minor, fee_minor, principal_minor AS before_refunds_minor, net_minor
FROM offsets;

-- The signed amount includes unused card credit. A missed allocation must
-- still fail reconciliation even when the resulting balance is negative.
DROP VIEW v_debt_coverage;
CREATE VIEW v_debt_coverage AS
SELECT b.account_id, b.kind, b.balance_minor, coalesce(sum(i.net_minor),0) AS scheduled_minor,
       b.balance_minor - coalesce(sum(i.net_minor),0) AS difference_minor
FROM v_account_balances b LEFT JOIN v_payable_installments i ON i.account_id=b.account_id
WHERE b.kind IN ('credit_card','pay_later','consumer_loan','personal_payable','receivable')
GROUP BY b.account_id;

PRAGMA user_version = 10;
