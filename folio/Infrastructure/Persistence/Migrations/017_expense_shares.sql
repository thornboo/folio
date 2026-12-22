-- One payment keeps its immutable cash or credit postings. These rows only
-- assign the cost and identify actual receipts recovering it.
CREATE TABLE expense_splits (
    id TEXT PRIMARY KEY REFERENCES operations(id),
    expense_id TEXT NOT NULL REFERENCES transactions(id),
    retired_by TEXT REFERENCES operations(id) CHECK (retired_by IS NULL OR retired_by<>id)
) STRICT;
CREATE UNIQUE INDEX one_expense_split ON expense_splits(expense_id) WHERE retired_by IS NULL;

CREATE TABLE expense_parts (
    id TEXT PRIMARY KEY,
    split_id TEXT NOT NULL REFERENCES expense_splits(id),
    ordinal INTEGER NOT NULL CHECK (ordinal BETWEEN 0 AND 99),
    kind TEXT NOT NULL CHECK (kind IN ('personal','advance','reimbursement')),
    name TEXT NOT NULL,
    amount_minor INTEGER NOT NULL CHECK (amount_minor>0),
    category_id TEXT REFERENCES categories(id),
    project_id TEXT REFERENCES projects(id),
    due_on TEXT CHECK (due_on IS NULL OR date(due_on,'+0 days') IS due_on),
    closed_by TEXT REFERENCES operations(id),
    UNIQUE(split_id,ordinal),
    CHECK ((kind='personal' AND due_on IS NULL AND closed_by IS NULL)
        OR (kind<>'personal' AND category_id IS NULL AND project_id IS NULL AND length(trim(name))>0))
) STRICT;

CREATE TABLE expense_recoveries (
    id TEXT PRIMARY KEY REFERENCES operations(id),
    part_id TEXT NOT NULL REFERENCES expense_parts(id),
    transaction_id TEXT NOT NULL REFERENCES transactions(id),
    amount_minor INTEGER NOT NULL CHECK (amount_minor>0),
    created_entry INTEGER NOT NULL CHECK (created_entry IN (0,1)),
    released_by TEXT REFERENCES operations(id) CHECK (released_by IS NULL OR released_by<>id)
) STRICT;
CREATE UNIQUE INDEX one_expense_recovery ON expense_recoveries(transaction_id) WHERE released_by IS NULL;
CREATE INDEX recoveries_by_part ON expense_recoveries(part_id) WHERE released_by IS NULL;

CREATE VIEW v_expense_recoveries AS
SELECT r.*,p.kind,p.name,s.expense_id
FROM expense_recoveries r JOIN expense_parts p ON p.id=r.part_id JOIN expense_splits s ON s.id=p.split_id
WHERE r.released_by IS NULL AND s.retired_by IS NULL;

CREATE TRIGGER expense_split_guard BEFORE INSERT ON expense_splits
WHEN NEW.retired_by IS NOT NULL OR NOT EXISTS (
    SELECT 1 FROM transactions t JOIN operations o ON o.id=NEW.id
    WHERE t.id=NEW.expense_id AND t.kind='expense' AND t.status='posted'
      AND o.actor='user' AND o.action='edit'
      AND NOT EXISTS (SELECT 1 FROM transactions u WHERE u.related_id=t.id AND u.kind='reversal' AND u.status='posted')
)
BEGIN
    SELECT RAISE(ABORT,'invalid purchase split');
END;
CREATE TRIGGER expense_split_retire BEFORE UPDATE ON expense_splits
WHEN NEW.id<>OLD.id OR NEW.expense_id<>OLD.expense_id OR OLD.retired_by IS NOT NULL
    OR NEW.retired_by IS NULL OR EXISTS (
        SELECT 1 FROM expense_parts p WHERE p.split_id=OLD.id AND
        (p.closed_by IS NOT NULL OR EXISTS (
            SELECT 1 FROM expense_recoveries r WHERE r.part_id=p.id AND r.released_by IS NULL))
    )
BEGIN
    SELECT RAISE(ABORT,'settled purchase cannot be resplit');
END;
CREATE TRIGGER expense_part_history BEFORE UPDATE ON expense_parts
WHEN NEW.id<>OLD.id OR NEW.split_id<>OLD.split_id OR NEW.ordinal<>OLD.ordinal
    OR NEW.kind<>OLD.kind OR NEW.name<>OLD.name OR NEW.amount_minor<>OLD.amount_minor
    OR NEW.category_id IS NOT OLD.category_id OR NEW.project_id IS NOT OLD.project_id OR NEW.due_on IS NOT OLD.due_on
    OR NOT EXISTS (SELECT 1 FROM expense_splits WHERE id=OLD.split_id AND retired_by IS NULL)
BEGIN
    SELECT RAISE(ABORT,'expense parts retain their original amounts');
END;

CREATE TRIGGER expense_recovery_guard BEFORE INSERT ON expense_recoveries
WHEN NEW.released_by IS NOT NULL OR NOT EXISTS (
    SELECT 1 FROM expense_parts p JOIN expense_splits s ON s.id=p.split_id
    JOIN transactions t ON t.id=s.expense_id JOIN transactions r ON r.id=NEW.transaction_id
    JOIN v_linkable_income i ON i.id=r.id JOIN operations o ON o.id=NEW.id
    WHERE p.id=NEW.part_id AND p.kind<>'personal' AND p.closed_by IS NULL AND s.retired_by IS NULL
      AND o.actor='user' AND o.action='edit' AND r.business_day>=t.business_day
      AND EXISTS (SELECT 1 FROM postings WHERE transaction_id=r.id AND amount_minor=NEW.amount_minor)
      AND NOT EXISTS (SELECT 1 FROM income_occurrences WHERE transaction_id=r.id AND reopened_by IS NULL)
      AND NOT EXISTS (SELECT 1 FROM fund_events WHERE transaction_id=r.id)
      AND NEW.amount_minor<=p.amount_minor-COALESCE((
          SELECT sum(amount_minor) FROM expense_recoveries WHERE part_id=p.id AND released_by IS NULL
      ),0)
)
BEGIN
    SELECT RAISE(ABORT,'invalid expense recovery');
END;
CREATE TRIGGER expense_recovery_history BEFORE UPDATE ON expense_recoveries
WHEN NEW.id<>OLD.id OR NEW.part_id<>OLD.part_id OR NEW.transaction_id<>OLD.transaction_id
    OR NEW.amount_minor<>OLD.amount_minor OR NEW.created_entry<>OLD.created_entry
    OR OLD.released_by IS NOT NULL OR NEW.released_by IS NULL
BEGIN
    SELECT RAISE(ABORT,'recovery link can only be released once');
END;
CREATE TRIGGER recovery_income_guard BEFORE INSERT ON income_occurrences
WHEN EXISTS (SELECT 1 FROM expense_recoveries WHERE transaction_id=NEW.transaction_id AND released_by IS NULL)
BEGIN
    SELECT RAISE(ABORT,'recovery cannot fulfill an income plan');
END;
CREATE TRIGGER recovery_fund_guard BEFORE INSERT ON fund_events
WHEN EXISTS (SELECT 1 FROM expense_recoveries WHERE transaction_id=NEW.transaction_id AND released_by IS NULL)
BEGIN
    SELECT RAISE(ABORT,'recovery cannot close a second claim');
END;

-- Merge for review only. Each receipt retains its own date, account and evidence.
CREATE TABLE expense_groups (
    id TEXT PRIMARY KEY REFERENCES operations(id),
    name TEXT NOT NULL CHECK (length(trim(name))>0),
    unmerged_by TEXT REFERENCES operations(id) CHECK (unmerged_by IS NULL OR unmerged_by<>id)
) STRICT;
CREATE TABLE expense_group_items (
    group_id TEXT NOT NULL REFERENCES expense_groups(id),
    expense_id TEXT NOT NULL REFERENCES transactions(id),
    PRIMARY KEY(group_id,expense_id)
) STRICT;
CREATE INDEX group_by_expense ON expense_group_items(expense_id);
CREATE VIEW v_expense_groups AS
SELECT g.id,g.name,i.expense_id FROM expense_groups g JOIN expense_group_items i ON i.group_id=g.id
WHERE g.unmerged_by IS NULL;
CREATE TRIGGER expense_group_guard BEFORE INSERT ON expense_group_items
WHEN EXISTS (SELECT 1 FROM v_expense_groups WHERE expense_id=NEW.expense_id)
    OR NOT EXISTS (
        SELECT 1 FROM transactions t JOIN expense_groups g ON g.id=NEW.group_id JOIN operations o ON o.id=g.id
        WHERE t.id=NEW.expense_id AND t.kind='expense' AND t.status='posted' AND g.unmerged_by IS NULL
            AND o.actor='user' AND o.action='edit'
            AND NOT EXISTS (SELECT 1 FROM transactions u WHERE u.related_id=t.id AND u.kind='reversal' AND u.status='posted')
    )
BEGIN
    SELECT RAISE(ABORT,'invalid purchase group');
END;

PRAGMA user_version=17;
