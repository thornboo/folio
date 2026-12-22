-- Keep existing monthly commitments and materialized occurrences unchanged.
-- monthly_day remains the calendar anchor for a repeating expense.
ALTER TABLE cash_commitments ADD COLUMN repeat_unit TEXT
    CHECK (repeat_unit IS NULL OR (monthly_day IS NOT NULL AND repeat_unit IN ('weekly','quarterly','yearly')));

-- Expected receipts do not belong in transactions, postings, or available cash.
CREATE TABLE income_plans (
    id TEXT PRIMARY KEY REFERENCES operations(id),
    name TEXT NOT NULL CHECK (length(trim(name))>0),
    account_id TEXT REFERENCES accounts(id),
    kind TEXT NOT NULL CHECK (kind IN ('salary','bonus','partTime','other')),
    amount_minor INTEGER NOT NULL CHECK (amount_minor>0),
    first_due_on TEXT NOT NULL CHECK (date(first_due_on,'+0 days') IS first_due_on),
    recurrence TEXT NOT NULL CHECK (recurrence IN ('once','weekly','monthly','quarterly','yearly')),
    is_variable INTEGER NOT NULL CHECK (is_variable IN (0,1)),
    stop_before TEXT CHECK (stop_before IS NULL OR (recurrence<>'once'
        AND date(stop_before,'+0 days') IS stop_before AND stop_before>=first_due_on))
) STRICT;

-- An occurrence is implicit until it is skipped or linked to an actual deposit.
-- Reopening retires only this association and keeps the audit history.
CREATE TABLE income_occurrences (
    id TEXT PRIMARY KEY REFERENCES operations(id),
    plan_id TEXT NOT NULL REFERENCES income_plans(id),
    due_on TEXT NOT NULL CHECK (date(due_on,'+0 days') IS due_on),
    transaction_id TEXT REFERENCES transactions(id),
    reopened_by TEXT REFERENCES operations(id),
    CHECK (reopened_by IS NULL OR (transaction_id IS NOT NULL AND reopened_by<>id))
) STRICT;
CREATE UNIQUE INDEX one_income_occurrence ON income_occurrences(plan_id,due_on) WHERE reopened_by IS NULL;
CREATE UNIQUE INDEX one_income_receipt ON income_occurrences(transaction_id)
    WHERE transaction_id IS NOT NULL AND reopened_by IS NULL;

CREATE VIEW v_linkable_income AS
SELECT t.id FROM transactions t JOIN postings p ON p.transaction_id=t.id AND p.amount_minor>0
JOIN accounts a ON a.id=p.account_id
WHERE t.status='posted' AND t.kind='income' AND a.is_spendable=1
    AND (t.business_day>a.known_from OR (t.business_day=a.known_from
         AND (a.opening_through IS NULL OR t.occurred_at>a.opening_through)))
    AND NOT EXISTS (SELECT 1 FROM transactions r WHERE r.related_id=t.id AND r.kind='reversal' AND r.status='posted');

CREATE TRIGGER income_occurrence_guard BEFORE INSERT ON income_occurrences
WHEN NEW.reopened_by IS NOT NULL OR NOT EXISTS (
    SELECT 1 FROM income_plans p JOIN operations o ON o.id=NEW.id
    WHERE p.id=NEW.plan_id AND o.actor='user' AND o.action IN ('plan','record')
      AND NEW.due_on>=p.first_due_on AND (p.stop_before IS NULL OR NEW.due_on<p.stop_before)
      AND (p.recurrence<>'once' OR NEW.due_on=p.first_due_on)
) OR (NEW.transaction_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM v_linkable_income WHERE id=NEW.transaction_id
))
BEGIN
    SELECT RAISE(ABORT,'invalid income occurrence');
END;

CREATE TRIGGER income_occurrence_history BEFORE UPDATE ON income_occurrences
WHEN NEW.id<>OLD.id OR NEW.plan_id<>OLD.plan_id OR NEW.due_on<>OLD.due_on
  OR NEW.transaction_id IS NOT OLD.transaction_id OR OLD.reopened_by IS NOT NULL OR NEW.reopened_by IS NULL
BEGIN
    SELECT RAISE(ABORT,'income history is immutable');
END;
CREATE TRIGGER income_occurrence_retain BEFORE DELETE ON income_occurrences
BEGIN
    SELECT RAISE(ABORT,'retain income history');
END;

PRAGMA user_version = 14;
