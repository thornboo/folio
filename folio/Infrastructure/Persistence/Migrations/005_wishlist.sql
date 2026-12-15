-- A wish is a plan. Its cash earmark stays in reserve_events, its price paid in postings.
ALTER TABLE goals ADD COLUMN note TEXT;
ALTER TABLE goals ADD COLUMN revision INTEGER NOT NULL DEFAULT 0 CHECK (revision >= 0);

-- Detaching a purchase closes a link, preserving how much was released or moved to debt.
CREATE TABLE goal_purchases (
    operation_id TEXT PRIMARY KEY REFERENCES operations(id),
    goal_id TEXT NOT NULL REFERENCES goals(id),
    transaction_id TEXT NOT NULL REFERENCES transactions(id),
    prior_status TEXT NOT NULL CHECK (prior_status IN ('watching','saving','paused')),
    released_minor INTEGER NOT NULL CHECK (released_minor >= 0),
    converted_minor INTEGER NOT NULL CHECK (converted_minor BETWEEN 0 AND released_minor),
    unlinked_by TEXT UNIQUE REFERENCES operations(id) CHECK (unlinked_by IS NULL OR unlinked_by <> operation_id)
) STRICT;
CREATE UNIQUE INDEX active_goal_purchase ON goal_purchases(goal_id) WHERE unlinked_by IS NULL;
CREATE UNIQUE INDEX one_wish_per_expense ON goal_purchases(transaction_id) WHERE unlinked_by IS NULL;

CREATE TRIGGER check_goal_purchase BEFORE INSERT ON goal_purchases
WHEN NEW.unlinked_by IS NOT NULL
  OR NOT EXISTS (
    SELECT 1 FROM goals g JOIN operations o ON o.id=NEW.operation_id
    LEFT JOIN v_reserves r ON r.goal_id=g.id
    WHERE g.id=NEW.goal_id AND g.status=NEW.prior_status AND o.actor='user'
      AND (g.cooling_until IS NULL OR g.cooling_until<=o.created_at)
      AND coalesce(r.reserved_minor,0)=NEW.released_minor
  )
  OR NOT EXISTS (
    SELECT 1 FROM transactions t WHERE t.id=NEW.transaction_id AND t.kind='expense' AND t.status='posted'
      AND NOT EXISTS (SELECT 1 FROM transactions r WHERE r.related_id=t.id AND r.kind='reversal' AND r.status='posted')
  )
  OR EXISTS (SELECT 1 FROM cash_commitments WHERE direction='out' AND settled_by=NEW.transaction_id)
  OR (NEW.converted_minor>0 AND NOT EXISTS (
    SELECT 1 FROM v_installment_balances i JOIN debt_plans d ON d.id=i.plan_id
    WHERE i.installment_id=NEW.transaction_id AND i.plan_id=d.origin_id AND i.plan_id=NEW.transaction_id
      AND i.direction='out' AND i.principal_minor>=NEW.converted_minor
  ))
BEGIN
    SELECT RAISE(ABORT, 'invalid wish purchase');
END;

CREATE TRIGGER close_goal_purchase BEFORE UPDATE ON goal_purchases
WHEN OLD.unlinked_by IS NOT NULL OR NEW.unlinked_by IS NULL OR NEW.operation_id<>OLD.operation_id
  OR NEW.transaction_id<>OLD.transaction_id OR NEW.goal_id<>OLD.goal_id OR NEW.prior_status<>OLD.prior_status
  OR NEW.released_minor<>OLD.released_minor OR NEW.converted_minor<>OLD.converted_minor
BEGIN
    SELECT RAISE(ABORT, 'only unlink a current wish purchase');
END;
CREATE TRIGGER retain_goal_purchase BEFORE DELETE ON goal_purchases
BEGIN
    SELECT RAISE(ABORT, 'retain wish purchase history');
END;

CREATE TRIGGER bill_excludes_wish_insert BEFORE INSERT ON cash_commitments
WHEN NEW.direction='out' AND EXISTS (
    SELECT 1 FROM goal_purchases WHERE transaction_id=NEW.settled_by AND unlinked_by IS NULL)
BEGIN
    SELECT RAISE(ABORT, 'expense already linked to a wish');
END;
CREATE TRIGGER bill_excludes_wish_update BEFORE UPDATE OF direction,settled_by ON cash_commitments
WHEN NEW.direction='out' AND EXISTS (
    SELECT 1 FROM goal_purchases WHERE transaction_id=NEW.settled_by AND unlinked_by IS NULL)
BEGIN
    SELECT RAISE(ABORT, 'expense already linked to a wish');
END;

PRAGMA user_version = 5;
