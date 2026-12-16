-- A goal earmarks cash already on the ledger. Nothing here changes postings or bank holds.
CREATE TABLE savings_goals (
    id TEXT PRIMARY KEY REFERENCES operations(id),
    name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 80),
    target_minor INTEGER CHECK (target_minor > 0),
    target_on TEXT CHECK (target_on IS NULL OR date(target_on,'+0 days') IS target_on),
    monthly_minor INTEGER CHECK (monthly_minor > 0),
    income_percent INTEGER CHECK (income_percent BETWEEN 1 AND 100),
    paused INTEGER NOT NULL DEFAULT 0 CHECK (paused IN (0,1)),
    revision INTEGER NOT NULL DEFAULT 0 CHECK (revision >= 0),
    CHECK (monthly_minor IS NULL OR income_percent IS NULL)
) STRICT;

-- A transfer claims amount_minor of an existing journal. Only amount_minor - moved_minor
-- is new saving. A withdrawal can optionally explain a real transfer in the other direction.
CREATE TABLE savings_events (
    operation_id TEXT PRIMARY KEY REFERENCES operations(id),
    goal_id TEXT NOT NULL REFERENCES savings_goals(id),
    business_day TEXT NOT NULL CHECK (date(business_day,'+0 days') IS business_day),
    kind TEXT NOT NULL CHECK (kind IN ('reserve','transfer','withdraw')),
    account_id TEXT NOT NULL REFERENCES accounts(id),
    destination_id TEXT REFERENCES accounts(id) CHECK (destination_id <> account_id),
    transaction_id TEXT REFERENCES transactions(id),
    amount_minor INTEGER NOT NULL CHECK (amount_minor > 0),
    moved_minor INTEGER NOT NULL DEFAULT 0 CHECK (moved_minor BETWEEN 0 AND amount_minor),
    unlinked_by TEXT UNIQUE REFERENCES operations(id) CHECK (unlinked_by <> operation_id),
    CHECK ((transaction_id IS NULL) = (destination_id IS NULL)),
    CHECK (kind <> 'reserve' OR transaction_id IS NULL),
    CHECK (kind <> 'transfer' OR transaction_id IS NOT NULL),
    CHECK (kind = 'transfer' OR moved_minor = 0)
) STRICT;
CREATE INDEX savings_by_goal ON savings_events(goal_id);
CREATE UNIQUE INDEX savings_by_transfer ON savings_events(transaction_id,goal_id)
    WHERE transaction_id IS NOT NULL AND unlinked_by IS NULL;

-- Feed each account's movements to sum in confirmation order. Summing every withdrawal
-- before the matching transfer receipts can overflow even when every balance fits.
CREATE VIEW v_savings_positions AS
SELECT goal_id, account_id, sum(delta) AS reserved_minor FROM (
    SELECT rowid AS sequence, goal_id, account_id,
           CASE kind WHEN 'reserve' THEN amount_minor WHEN 'withdraw' THEN -amount_minor ELSE -moved_minor END AS delta
    FROM savings_events WHERE unlinked_by IS NULL
    UNION ALL
    SELECT rowid, goal_id, destination_id, amount_minor FROM savings_events
    WHERE kind='transfer' AND unlinked_by IS NULL
    ORDER BY sequence
) GROUP BY goal_id, account_id;

-- Never infer a savings deposit from an amount, a date or an account name.
CREATE VIEW v_savings_transfers AS
SELECT t.id AS transaction_id, src.id AS account_id, dst.id AS destination_id, incoming.amount_minor
FROM transactions t
JOIN operations o ON o.id=t.id AND o.actor='user' AND o.action='record'
JOIN postings outgoing ON outgoing.transaction_id=t.id AND outgoing.amount_minor<0
JOIN postings incoming ON incoming.transaction_id=t.id AND incoming.amount_minor=-outgoing.amount_minor
JOIN accounts src ON src.id=outgoing.account_id AND src.is_spendable=1 AND src.archived_at IS NULL
JOIN accounts dst ON dst.id=incoming.account_id AND dst.is_spendable=1 AND dst.archived_at IS NULL
WHERE t.id=t.operation_id AND t.kind='transfer' AND t.status='posted' AND src.id<>dst.id
    AND t.business_day>=src.known_from AND t.business_day>=dst.known_from
    AND (SELECT count(*) FROM postings p WHERE p.transaction_id=t.id)=2
    AND NOT EXISTS (
        SELECT 1 FROM transactions r WHERE r.related_id=t.id AND r.kind='reversal' AND r.status='posted'
    );

CREATE TRIGGER check_savings_event BEFORE INSERT ON savings_events
BEGIN
    SELECT RAISE(ABORT, 'invalid savings operation')
    WHERE NEW.unlinked_by IS NOT NULL OR NOT EXISTS (
        SELECT 1 FROM operations o JOIN accounts a ON a.id=NEW.account_id
        WHERE o.id=NEW.operation_id AND o.actor='user' AND o.action IN ('reserve','release','plan')
          AND a.is_spendable=1 AND a.archived_at IS NULL AND a.known_from<=NEW.business_day
    );
    SELECT RAISE(ABORT, 'invalid or fully assigned savings transfer')
    WHERE NEW.transaction_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM v_savings_transfers t WHERE t.transaction_id=NEW.transaction_id
          AND t.account_id=NEW.account_id AND t.destination_id=NEW.destination_id
          AND NEW.amount_minor <= t.amount_minor - coalesce((
              SELECT sum(amount_minor) FROM savings_events
              WHERE transaction_id=NEW.transaction_id AND unlinked_by IS NULL
          ),0)
    );
    SELECT RAISE(ABORT, 'move existing savings first')
    WHERE NEW.kind='transfer' AND NEW.moved_minor<>min(NEW.amount_minor,coalesce((
        SELECT reserved_minor FROM v_savings_positions
        WHERE goal_id=NEW.goal_id AND account_id=NEW.account_id
    ),0));
    SELECT RAISE(ABORT, 'insufficient savings')
    WHERE NEW.kind='withdraw' AND NEW.amount_minor>coalesce((
        SELECT reserved_minor FROM v_savings_positions
        WHERE goal_id=NEW.goal_id AND account_id=NEW.account_id
    ),0);
    SELECT RAISE(ABORT, 'savings target exceeded')
    WHERE NEW.kind<>'withdraw' AND NEW.amount_minor-NEW.moved_minor >
        (SELECT target_minor FROM savings_goals WHERE id=NEW.goal_id)
        - coalesce((SELECT sum(reserved_minor) FROM v_savings_positions WHERE goal_id=NEW.goal_id),0);
END;

CREATE TRIGGER close_savings_event BEFORE UPDATE ON savings_events
WHEN OLD.unlinked_by IS NOT NULL OR NEW.unlinked_by IS NULL OR NEW.operation_id<>OLD.operation_id
    OR NEW.goal_id<>OLD.goal_id OR NEW.business_day<>OLD.business_day OR NEW.kind<>OLD.kind
    OR NEW.account_id<>OLD.account_id OR NEW.destination_id IS NOT OLD.destination_id
    OR NEW.transaction_id IS NOT OLD.transaction_id OR NEW.amount_minor<>OLD.amount_minor
    OR NEW.moved_minor<>OLD.moved_minor OR NOT EXISTS (
        SELECT 1 FROM operations WHERE id=NEW.unlinked_by AND actor='user' AND action='undo' AND undo_of=OLD.operation_id
    )
BEGIN
    SELECT RAISE(ABORT, 'only undo an active savings event');
END;

CREATE TRIGGER check_savings_undo AFTER UPDATE OF unlinked_by ON savings_events
WHEN EXISTS (SELECT 1 FROM v_savings_positions WHERE goal_id=OLD.goal_id AND reserved_minor<0)
    OR (SELECT sum(reserved_minor) FROM v_savings_positions WHERE goal_id=OLD.goal_id)
       > (SELECT target_minor FROM savings_goals WHERE id=OLD.goal_id)
BEGIN
    SELECT RAISE(ABORT, 'undo would invalidate savings');
END;

CREATE TRIGGER retain_savings_event BEFORE DELETE ON savings_events
BEGIN
    SELECT RAISE(ABORT, 'retain savings history');
END;

CREATE TRIGGER savings_target_guard BEFORE UPDATE OF target_minor ON savings_goals
WHEN NEW.target_minor < (SELECT sum(reserved_minor) FROM v_savings_positions WHERE goal_id=OLD.id)
BEGIN
    SELECT RAISE(ABORT, 'target below current savings');
END;

CREATE TRIGGER protect_savings_transfer BEFORE UPDATE OF status ON transactions
WHEN NEW.status='posted' AND NEW.kind='reversal' AND EXISTS (
    SELECT 1 FROM savings_events WHERE transaction_id=NEW.related_id AND unlinked_by IS NULL
)
BEGIN
    SELECT RAISE(ABORT, 'unlink savings before reversing transfer');
END;

PRAGMA user_version = 6;
