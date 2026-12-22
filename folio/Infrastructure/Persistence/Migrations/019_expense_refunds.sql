-- Pin each refund to the shares it actually reduced. Reopening a claim
-- or undoing another refund must not move money between people.
CREATE TABLE expense_refund_parts (
    refund_id TEXT NOT NULL REFERENCES transactions(id),
    part_id TEXT NOT NULL REFERENCES expense_parts(id),
    amount_minor INTEGER NOT NULL CHECK (amount_minor>0),
    PRIMARY KEY (refund_id,part_id)
) STRICT;
CREATE INDEX refunds_by_part ON expense_refund_parts(part_id);
CREATE TRIGGER refund_part_guard BEFORE INSERT ON expense_refund_parts
WHEN NOT EXISTS (
    SELECT 1 FROM transactions r JOIN expense_splits s ON s.expense_id=r.related_id
    JOIN expense_parts p ON p.split_id=s.id
    WHERE r.id=NEW.refund_id AND r.kind='refund' AND s.retired_by IS NULL AND p.id=NEW.part_id
)
BEGIN
    SELECT RAISE(ABORT,'refund belongs to another expense');
END;
CREATE TRIGGER retain_refund_part BEFORE DELETE ON expense_refund_parts BEGIN
    SELECT RAISE(ABORT,'retain refund allocation');
END;
CREATE TRIGGER immutable_refund_part BEFORE UPDATE ON expense_refund_parts BEGIN
    SELECT RAISE(ABORT,'refund allocation is immutable');
END;

-- For an existing split on upgrade, or a new split of an already refunded
-- purchase, intersect the ranges of refundable shares and posted refunds.
-- This preserves the original personal-first order and excludes cash received.
CREATE VIEW v_initial_expense_refunds AS
WITH capacity AS (
    SELECT s.id AS split_id,p.id AS part_id,p.ordinal,p.kind,
           p.amount_minor-coalesce((SELECT sum(r.amount_minor) FROM v_expense_recoveries r
                                    WHERE r.part_id=p.id),0) AS room
    FROM expense_splits s JOIN expense_parts p ON p.split_id=s.id WHERE s.retired_by IS NULL
), parts AS (
    SELECT *,sum(room) OVER (PARTITION BY split_id ORDER BY kind<>'personal',ordinal) AS high
    FROM capacity
), refunds AS (
    SELECT s.id AS split_id,r.id AS refund_id,l.amount_minor,
           sum(l.amount_minor) OVER (PARTITION BY s.id ORDER BY r.occurred_at,r.id) AS high
    FROM expense_splits s JOIN transactions r ON r.related_id=s.expense_id
    JOIN postings l ON l.transaction_id=r.id AND l.amount_minor>0
    WHERE s.retired_by IS NULL AND r.kind='refund' AND r.status='posted'
      AND NOT EXISTS (SELECT 1 FROM transactions u
                      WHERE u.related_id=r.id AND u.kind='reversal' AND u.status='posted')
)
SELECT p.split_id,r.refund_id,p.part_id,
       min(p.high,r.high)-max(p.high-p.room,r.high-r.amount_minor) AS amount_minor
FROM parts p JOIN refunds r ON r.split_id=p.split_id
WHERE p.room>0 AND p.high>r.high-r.amount_minor AND r.high>p.high-p.room;

INSERT INTO expense_refund_parts(refund_id,part_id,amount_minor)
SELECT refund_id,part_id,amount_minor FROM v_initial_expense_refunds;

-- A pre-opening statement credit can clear an existing receivable without
-- posting cash again. It is still ineligible for scheduled income.
CREATE VIEW v_expense_recovery_candidates AS
SELECT t.id,t.business_day,l.account_id,l.amount_minor
FROM transactions t JOIN postings l ON l.transaction_id=t.id AND l.amount_minor>0
JOIN accounts a ON a.id=l.account_id AND a.is_spendable=1
WHERE t.status='posted' AND t.kind='income'
  AND NOT EXISTS (SELECT 1 FROM transactions u WHERE u.related_id=t.id AND u.kind='reversal' AND u.status='posted')
  AND NOT EXISTS (SELECT 1 FROM income_occurrences WHERE transaction_id=t.id AND reopened_by IS NULL)
  AND NOT EXISTS (SELECT 1 FROM fund_events WHERE transaction_id=t.id)
  AND NOT EXISTS (SELECT 1 FROM expense_recoveries WHERE transaction_id=t.id AND released_by IS NULL);

DROP TRIGGER expense_recovery_guard;
CREATE TRIGGER expense_recovery_guard BEFORE INSERT ON expense_recoveries
WHEN NEW.released_by IS NOT NULL OR NOT EXISTS (
    SELECT 1 FROM expense_parts p JOIN expense_splits s ON s.id=p.split_id
    JOIN transactions t ON t.id=s.expense_id JOIN operations o ON o.id=NEW.id
    JOIN v_expense_recovery_candidates r ON r.id=NEW.transaction_id
    WHERE p.id=NEW.part_id AND p.kind<>'personal' AND p.closed_by IS NULL AND s.retired_by IS NULL
      AND o.actor='user' AND o.action='edit' AND r.business_day>=t.business_day
      AND r.amount_minor=NEW.amount_minor
      AND NEW.amount_minor<=p.amount_minor-coalesce((
          SELECT sum(amount_minor) FROM expense_recoveries WHERE part_id=p.id AND released_by IS NULL
      ),0)-coalesce((
          SELECT sum(x.amount_minor) FROM expense_refund_parts x WHERE x.part_id=p.id
          AND NOT EXISTS (SELECT 1 FROM transactions u
              WHERE u.related_id=x.refund_id AND u.kind='reversal' AND u.status='posted')
      ),0)
)
BEGIN
    SELECT RAISE(ABORT,'invalid expense recovery');
END;

PRAGMA user_version=19;
