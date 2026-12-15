-- Extend the original singleton without rewriting prior one-off dates or living costs.
ALTER TABLE planning_preferences ADD COLUMN payday_day INTEGER
    CHECK (payday_day IS NULL OR (next_payday IS NULL AND payday_day BETWEEN 1 AND 31));
ALTER TABLE planning_preferences ADD COLUMN reserve_future_credit INTEGER NOT NULL DEFAULT 1
    CHECK (reserve_future_credit IN (0,1));

-- A monthly series starts with a normal bill. Materialize later occurrences only on action.
ALTER TABLE cash_commitments ADD COLUMN monthly_day INTEGER
    CHECK (monthly_day IS NULL OR (direction = 'out' AND monthly_day BETWEEN 1 AND 31));
ALTER TABLE cash_commitments ADD COLUMN series_id TEXT REFERENCES cash_commitments(id)
    CHECK (series_id IS NULL OR (direction = 'out' AND id <> series_id AND monthly_day IS NULL));
ALTER TABLE cash_commitments ADD COLUMN stop_before TEXT
    CHECK (stop_before IS NULL OR (monthly_day IS NOT NULL AND
        date(stop_before,'+0 days') IS stop_before AND stop_before >= due_on));
CREATE UNIQUE INDEX one_monthly_occurrence ON cash_commitments(series_id, due_on) WHERE series_id IS NOT NULL;
CREATE UNIQUE INDEX one_expense_per_bill ON cash_commitments(settled_by)
    WHERE direction = 'out' AND settled_by IS NOT NULL;

PRAGMA user_version = 2;
