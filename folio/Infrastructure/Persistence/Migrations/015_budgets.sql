-- A budget is a comparison against posted spending. It never creates
-- cash commitments, journal entries, holds or reserve events.
-- Old rows keep their inclusive, fixed date range.
ALTER TABLE budgets ADD COLUMN cycle TEXT NOT NULL DEFAULT 'custom'
    CHECK (cycle IN ('weekly','monthly','payday','custom'));
ALTER TABLE budgets ADD COLUMN payday_day INTEGER CHECK (payday_day BETWEEN 1 AND 31);
ALTER TABLE budgets ADD COLUMN revision INTEGER NOT NULL DEFAULT 0 CHECK (revision>=0);
ALTER TABLE budgets ADD COLUMN archived_at INTEGER;
CREATE INDEX budgets_by_scope ON budgets(category_id,project_id,cycle) WHERE archived_at IS NULL;

-- Confirmed, temporary changes expire at the end of the selected period.
CREATE TABLE budget_period_limits (
    budget_id TEXT NOT NULL REFERENCES budgets(id),
    starts_on TEXT NOT NULL CHECK (date(starts_on,'+0 days') IS starts_on),
    ends_on TEXT NOT NULL CHECK (date(ends_on,'+0 days') IS ends_on AND ends_on>=starts_on),
    limit_minor INTEGER NOT NULL CHECK (limit_minor>=0),
    operation_id TEXT NOT NULL UNIQUE REFERENCES operations(id),
    PRIMARY KEY(budget_id,starts_on)
) STRICT;

CREATE TRIGGER budget_scope_guard BEFORE INSERT ON budgets
WHEN (NEW.cycle='payday')<>(NEW.payday_day IS NOT NULL)
    OR (NEW.category_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM categories WHERE id=NEW.category_id AND kind='expense' AND archived_at IS NULL))
    OR (NEW.project_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM projects WHERE id=NEW.project_id AND archived_at IS NULL))
BEGIN
    SELECT RAISE(ABORT,'invalid budget scope');
END;

CREATE TRIGGER budget_limit_guard BEFORE INSERT ON budget_period_limits
WHEN NOT EXISTS (
    SELECT 1 FROM budgets b JOIN operations o ON o.id=NEW.operation_id
    WHERE b.id=NEW.budget_id AND b.archived_at IS NULL AND b.starts_on<=NEW.starts_on
        AND o.actor='user' AND o.action='plan'
)
BEGIN
    SELECT RAISE(ABORT,'budget change requires confirmation');
END;

PRAGMA user_version = 15;
