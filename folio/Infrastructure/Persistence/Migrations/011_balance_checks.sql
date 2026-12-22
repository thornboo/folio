-- One immutable observation, optionally followed by a separate user-confirmed
-- journal. Each manual observation owns a source scope so two deliberate checks
-- in one second remain distinct and a retry is still keyed by operation ID.
ALTER TABLE balance_checks ADD COLUMN note TEXT CHECK (note IS NULL OR length(note) BETWEEN 1 AND 160);
CREATE INDEX balance_by_account ON balance_checks(account_id,as_of DESC);

CREATE TABLE balance_adjustments (
    id TEXT PRIMARY KEY REFERENCES transactions(id),
    check_id TEXT NOT NULL UNIQUE REFERENCES balance_checks(id)
) STRICT;

CREATE TRIGGER balance_check_guard BEFORE INSERT ON balance_checks
WHEN NEW.source_scope LIKE 'manual:%'
BEGIN
    SELECT RAISE(ABORT, 'balance check must match current account and operation')
    WHERE NEW.source_scope <> 'manual:' || NEW.id OR NEW.confirmed_at IS NOT NEW.as_of
       OR typeof(NEW.observed_minor-NEW.ledger_minor)<>'integer'
       OR NEW.observed_minor-NEW.ledger_minor=-9223372036854775808
       OR NEW.observed_minor=-9223372036854775808
       OR NOT EXISTS (
           SELECT 1 FROM operations o JOIN accounts a ON a.id=NEW.account_id
           JOIN v_account_balances b ON b.account_id=a.id
           WHERE o.id=NEW.id AND o.action='reconcile' AND o.actor='user' AND o.grant_id IS NULL
             AND a.archived_at IS NULL AND b.balance_minor=NEW.ledger_minor
             AND ((a.is_spendable=1 AND NEW.observed_minor>=0) OR a.kind IN ('credit_card','pay_later'))
       );
END;

CREATE TRIGGER balance_adjustment_guard BEFORE INSERT ON balance_adjustments
BEGIN
    SELECT RAISE(ABORT, 'invalid or stale balance check')
    WHERE NOT EXISTS (
        SELECT 1 FROM balance_checks c JOIN v_account_balances b ON b.account_id=c.account_id
        JOIN transactions t ON t.id=NEW.id
        WHERE c.id=NEW.check_id AND c.source_scope='manual:' || c.id
          AND c.ledger_minor=b.balance_minor AND c.observed_minor<>c.ledger_minor
          AND t.kind='adjustment' AND t.status='draft' AND t.occurred_at>=c.as_of
          AND NOT EXISTS (SELECT 1 FROM balance_checks n
                          WHERE n.account_id=c.account_id AND n.source_scope='manual:' || n.id
                            AND (n.as_of,n.rowid)>(c.as_of,c.rowid))
    );
END;

-- Reused when inspecting restored ledgers. Historical balances must be checked
-- against the saved observation, never against today's live balance.
CREATE VIEW v_balance_audit AS
SELECT c.id AS check_id, m.id AS adjustment_id,
    (o.actor='user' AND o.action='reconcile' AND o.grant_id IS NULL
     AND c.confirmed_at=c.as_of AND c.as_of BETWEEN -62135596800 AND 253402300799
     AND typeof(c.observed_minor-c.ledger_minor)='integer'
     AND c.observed_minor-c.ledger_minor<>-9223372036854775808 AND c.observed_minor<>-9223372036854775808
     AND ((a.is_spendable=1 AND c.observed_minor>=0) OR a.kind IN ('credit_card','pay_later'))
     AND (m.id IS NULL OR (
         t.kind='adjustment' AND t.operation_id=t.id AND t.related_id IS NULL AND t.occurred_at>=c.as_of
         AND ao.action='reconcile' AND ao.actor='user' AND ao.grant_id IS NULL
         AND t.business_day>=a.known_from
         AND (t.business_day>a.known_from OR a.opening_through IS NULL OR t.occurred_at>a.opening_through)
         AND (SELECT count(*) FROM postings WHERE transaction_id=t.id)=2
         AND EXISTS (SELECT 1 FROM postings p WHERE p.transaction_id=t.id AND p.account_id=c.account_id
             AND p.installment_id IS NULL
             AND p.amount_minor=CASE WHEN a.is_spendable=1 THEN c.observed_minor-c.ledger_minor
                                     ELSE c.ledger_minor-c.observed_minor END)
         AND EXISTS (SELECT 1 FROM postings p JOIN accounts e ON e.id=p.account_id
                     WHERE p.transaction_id=t.id AND e.kind='equity' AND p.installment_id IS NULL)
         AND (u.id IS NULL OR (uo.actor='user' AND uo.action='undo' AND uo.undo_of=t.id
                               AND uo.grant_id IS NULL AND u.occurred_at>=t.occurred_at
                               AND u.business_day=t.business_day))
     ))) AS valid
FROM balance_checks c JOIN accounts a ON a.id=c.account_id
LEFT JOIN operations o ON o.id=c.id
LEFT JOIN balance_adjustments m ON m.check_id=c.id
LEFT JOIN transactions t ON t.id=m.id LEFT JOIN operations ao ON ao.id=t.operation_id
LEFT JOIN transactions u ON u.related_id=t.id AND u.kind='reversal' AND u.status='posted'
LEFT JOIN operations uo ON uo.id=u.operation_id
WHERE c.source_scope='manual:' || c.id;

CREATE TRIGGER balance_post_guard BEFORE UPDATE OF status ON transactions
WHEN NEW.kind='adjustment' AND NEW.status='posted'
BEGIN
    SELECT RAISE(ABORT, 'adjustment must offset one confirmed balance against equity')
    WHERE NOT EXISTS (SELECT 1 FROM v_balance_audit WHERE adjustment_id=NEW.id AND valid=1);
END;
CREATE TRIGGER balance_reversal_guard BEFORE UPDATE OF status ON transactions
WHEN NEW.kind='reversal' AND NEW.status='posted'
    AND EXISTS (SELECT 1 FROM balance_adjustments WHERE id=NEW.related_id)
BEGIN
    SELECT RAISE(ABORT, 'invalid balance adjustment undo')
    WHERE NOT EXISTS (
        SELECT 1 FROM operations o JOIN transactions original ON original.id=NEW.related_id
        WHERE o.id=NEW.operation_id AND o.undo_of=original.id AND o.action='undo' AND o.actor='user'
          AND o.grant_id IS NULL AND NEW.occurred_at>=original.occurred_at AND NEW.business_day=original.business_day
    );
END;
CREATE TRIGGER balance_check_no_update BEFORE UPDATE ON balance_checks
WHEN OLD.source_scope='manual:' || OLD.id OR NEW.source_scope='manual:' || NEW.id
BEGIN SELECT RAISE(ABORT, 'retain the original balance check'); END;
CREATE TRIGGER balance_check_no_delete BEFORE DELETE ON balance_checks
WHEN OLD.source_scope='manual:' || OLD.id
BEGIN SELECT RAISE(ABORT, 'retain the original balance check'); END;
CREATE TRIGGER balance_link_no_update BEFORE UPDATE ON balance_adjustments
BEGIN SELECT RAISE(ABORT, 'reverse the balance adjustment instead'); END;
CREATE TRIGGER balance_link_no_delete BEFORE DELETE ON balance_adjustments
BEGIN SELECT RAISE(ABORT, 'reverse the balance adjustment instead'); END;

-- A downward debt correction offsets this card's open principal in the same
-- order as surplus credit. It is neither a payment nor a merchant refund.
CREATE VIEW v_credit_offsets AS
SELECT p.account_id,p.amount_minor,p.business_day,p.occurred_at
FROM balance_adjustments m JOIN v_posted_lines p ON p.transaction_id=m.id
WHERE p.account_kind IN ('pay_later','credit_card') AND p.amount_minor>0
  AND NOT EXISTS (SELECT 1 FROM transactions r
                  WHERE r.kind='reversal' AND r.status='posted' AND r.related_id=m.id);

-- Upward debt corrections own a real due date. When reversed, cancel only the
-- original principal and leave the issuer's closed bills and cash payments intact.
DROP VIEW v_debt_coverage;
DROP VIEW v_payable_installments;
CREATE VIEW v_payable_installments AS
WITH positions AS (
    SELECT b.*, t.business_day, t.occurred_at, t.rowid AS entry_order,
           (a.kind IN ('credit_card','pay_later') AND b.plan_id=b.installment_id AND d.origin_id=b.plan_id) AS ordinary,
           coalesce(f.refunded_minor,0) AS refunded_minor, coalesce(c.credit_minor,0) AS credit_minor,
           b.principal_minor - coalesce(f.refunded_minor,0) -
             CASE WHEN t.kind='adjustment' AND EXISTS (
                 SELECT 1 FROM transactions u WHERE u.kind='reversal' AND u.status='posted' AND u.related_id=t.id
             ) THEN i.principal_minor ELSE 0 END AS net_minor
    FROM v_installment_balances b JOIN installments i ON i.id=b.installment_id
    JOIN accounts a ON a.id=b.account_id JOIN debt_plans d ON d.id=b.plan_id
    LEFT JOIN transactions t ON t.id=d.origin_id
    LEFT JOIN (
        SELECT purchase_id, account_id, sum(amount_minor) AS refunded_minor
        FROM v_credit_returns GROUP BY purchase_id,account_id
    ) f ON f.purchase_id=b.installment_id AND f.account_id=b.account_id
    LEFT JOIN (
        SELECT account_id,sum(amount_minor) AS credit_minor FROM v_credit_offsets GROUP BY account_id
    ) c ON c.account_id=b.account_id
), offsets AS (
    SELECT *,
           sum(min(0,net_minor)) OVER (PARTITION BY account_id,ordinary) - credit_minor AS surplus_delta,
           sum(max(0,net_minor)) OVER (PARTITION BY account_id,ordinary
               ORDER BY business_day,occurred_at,entry_order,installment_id ROWS UNBOUNDED PRECEDING) AS running_due
    FROM positions
)
SELECT installment_id, plan_id, account_id, sequence, due_on, statement_id, direction,
       CASE WHEN ordinary THEN max(0,min(net_minor,running_due+surplus_delta))
            ELSE principal_minor END AS principal_minor,
       interest_minor, fee_minor, principal_minor AS before_refunds_minor, net_minor, refunded_minor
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

PRAGMA user_version = 11;
