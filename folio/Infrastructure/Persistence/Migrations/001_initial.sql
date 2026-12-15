-- folio v1 · New databases only. A failed migration must roll back as a unit.
-- Every new connection must also set both PRAGMAs before starting a transaction.
-- UTC timestamps are epoch seconds. Business dates are local YYYY-MM-DD.
-- All amounts are CNY fen. No live customer balances or sample data are seeded.
PRAGMA foreign_keys = ON;
PRAGMA recursive_triggers = ON;
BEGIN IMMEDIATE;

-- 1. One personal ledger. Typed accounts include internal ledger counterparts.
CREATE TABLE accounts (
    id TEXT PRIMARY KEY CHECK (length(trim(id)) > 0),
    name TEXT NOT NULL CHECK (length(trim(name)) > 0),
    kind TEXT NOT NULL CHECK (kind IN (
        'cash','bank','wallet','cash_fund','stored_value','receivable',
        'credit_card','pay_later','personal_payable','consumer_loan',
        'income','expense','equity','suspense'
    )),
    currency TEXT NOT NULL DEFAULT 'CNY' CHECK (currency = 'CNY'),
    is_spendable INTEGER NOT NULL DEFAULT 0 CHECK (is_spendable IN (0,1)),
    known_from TEXT CHECK (known_from IS NULL OR date(known_from,'+0 days') IS known_from),
    restricted_to_id TEXT REFERENCES parties(id),
    expires_on TEXT CHECK (expires_on IS NULL OR date(expires_on,'+0 days') IS expires_on),
    archived_at INTEGER,
    CHECK (kind = 'stored_value' OR (restricted_to_id IS NULL AND expires_on IS NULL)),
    CHECK (is_spendable = 0 OR kind IN ('cash','bank','wallet','cash_fund'))
) STRICT;

CREATE TABLE parties (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL CHECK (length(trim(name)) > 0),
    kind TEXT NOT NULL CHECK (kind IN ('merchant','person','institution')),
    archived_at INTEGER
) STRICT;

CREATE TABLE party_aliases (
    party_id TEXT NOT NULL REFERENCES parties(id),
    provider TEXT NOT NULL,
    alias TEXT NOT NULL CHECK (length(trim(alias)) > 0),
    PRIMARY KEY (party_id, provider, alias)
) STRICT;
CREATE INDEX aliases_by_provider ON party_aliases(provider, alias);

CREATE TABLE categories (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL CHECK (length(trim(name)) > 0),
    kind TEXT NOT NULL CHECK (kind IN ('income','expense')),
    parent_id TEXT REFERENCES categories(id),
    archived_at INTEGER,
    CHECK (parent_id IS NULL OR parent_id <> id)
) STRICT;
CREATE UNIQUE INDEX root_category_names ON categories(kind, name) WHERE parent_id IS NULL AND archived_at IS NULL;
CREATE UNIQUE INDEX child_category_names ON categories(parent_id, name) WHERE parent_id IS NOT NULL AND archived_at IS NULL;

CREATE TRIGGER category_insert_guard BEFORE INSERT ON categories
WHEN NEW.parent_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM categories WHERE id = NEW.parent_id AND kind = NEW.kind AND parent_id IS NULL
)
BEGIN
    SELECT RAISE(ABORT, 'category requires a root of the same kind');
END;

CREATE TRIGGER category_update_guard BEFORE UPDATE OF parent_id, kind ON categories
BEGIN
    SELECT RAISE(ABORT, 'category kind cannot change') WHERE NEW.kind <> OLD.kind;
    SELECT RAISE(ABORT, 'category depth exceeds two levels')
    WHERE NEW.parent_id IS NOT NULL AND (
        NOT EXISTS (SELECT 1 FROM categories WHERE id = NEW.parent_id AND kind = NEW.kind AND parent_id IS NULL)
        OR EXISTS (SELECT 1 FROM categories WHERE parent_id = OLD.id)
    );
END;

CREATE TABLE projects (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL CHECK (length(trim(name)) > 0),
    archived_at INTEGER
) STRICT;
CREATE TABLE tags (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL UNIQUE CHECK (length(trim(name)) > 0),
    archived_at INTEGER
) STRICT;

-- 2. Spending targets, approvals and command identity.
CREATE TABLE goals (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL CHECK (length(trim(name)) > 0),
    target_minor INTEGER NOT NULL CHECK (target_minor > 0),
    target_on TEXT CHECK (target_on IS NULL OR date(target_on,'+0 days') IS target_on),
    priority TEXT NOT NULL DEFAULT 'normal' CHECK (priority IN ('low','normal','high')),
    status TEXT NOT NULL DEFAULT 'watching' CHECK (status IN ('watching','saving','paused','achieved','cancelled')),
    cooling_until INTEGER,
    product_url TEXT
) STRICT;

-- Separate revocable capabilities. Only a per-goal grant can fund or release a wish.
CREATE TABLE grants (
    id TEXT PRIMARY KEY,
    action TEXT NOT NULL CHECK (action IN ('classify','match','reserve','release')),
    goal_id TEXT REFERENCES goals(id),
    account_id TEXT REFERENCES accounts(id),
    max_per_action_minor INTEGER CHECK (max_per_action_minor > 0),
    max_per_cycle_minor INTEGER CHECK (max_per_cycle_minor > 0),
    granted_at INTEGER NOT NULL,
    revoked_at INTEGER CHECK (revoked_at >= granted_at),
    CHECK ((action IN ('reserve','release')) = (goal_id IS NOT NULL)),
    CHECK (goal_id IS NULL OR account_id IS NULL),
    CHECK (action <> 'release' OR (max_per_action_minor IS NOT NULL AND max_per_cycle_minor IS NOT NULL))
) STRICT;

-- A request reuses the same id across retries. An undo is a different command.
CREATE TABLE operations (
    id TEXT PRIMARY KEY CHECK (length(trim(id)) > 0),
    actor TEXT NOT NULL CHECK (actor IN ('user','agent','rule','system')),
    action TEXT NOT NULL CHECK (action IN (
        'record','import','reconcile','classify','match','reserve','release','plan','edit','undo','restore'
    )),
    created_at INTEGER NOT NULL,
    grant_id TEXT REFERENCES grants(id),
    undo_of TEXT UNIQUE REFERENCES operations(id),
    CHECK (undo_of IS NULL OR (undo_of <> id AND action = 'undo')),
    CHECK (actor <> 'agent' OR grant_id IS NOT NULL)
) STRICT;

CREATE TRIGGER operation_grant_guard BEFORE INSERT ON operations
WHEN NEW.grant_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM grants WHERE id = NEW.grant_id AND action = NEW.action
    AND granted_at <= NEW.created_at AND revoked_at IS NULL
)
BEGIN
    SELECT RAISE(ABORT, 'grant is invalid, revoked or out of scope');
END;

CREATE TABLE change_log (
    operation_id TEXT NOT NULL REFERENCES operations(id),
    entity TEXT NOT NULL,
    entity_id TEXT NOT NULL,
    field TEXT NOT NULL,
    old_value TEXT,
    new_value TEXT,
    PRIMARY KEY (operation_id, entity, entity_id, field)
) STRICT;

-- 3. Header, postings and annotations. All financial writes start in draft.
CREATE TABLE transactions (
    id TEXT PRIMARY KEY CHECK (length(trim(id)) > 0),
    operation_id TEXT NOT NULL REFERENCES operations(id),
    kind TEXT NOT NULL CHECK (kind IN (
        'opening','income','expense','transfer','loan_draw','loan_out','repayment',
        'collection','refund','pending_transfer','reclassification','reversal','adjustment'
    )),
    business_day TEXT NOT NULL CHECK (date(business_day,'+0 days') IS business_day),
    occurred_at INTEGER NOT NULL,
    status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','posted')),
    related_id TEXT REFERENCES transactions(id),
    party_id TEXT REFERENCES parties(id),
    channel TEXT,
    platform TEXT,
    memo TEXT,
    CHECK (related_id IS NULL OR related_id <> id),
    CHECK (kind NOT IN ('reversal','refund','reclassification') OR related_id IS NOT NULL)
) STRICT;
CREATE INDEX journal_by_day ON transactions(business_day DESC, occurred_at DESC) WHERE status = 'posted';
CREATE INDEX journal_by_operation ON transactions(operation_id);
CREATE INDEX journal_by_related ON transactions(related_id);
CREATE UNIQUE INDEX one_reversal ON transactions(related_id) WHERE kind = 'reversal' AND status = 'posted';

-- 4. Credit statements are reconciliation evidence, not additional cash obligations.
CREATE TABLE credit_profiles (
    account_id TEXT PRIMARY KEY REFERENCES accounts(id),
    credit_limit_minor INTEGER CHECK (credit_limit_minor >= 0),
    statement_day INTEGER CHECK (statement_day BETWEEN 1 AND 31),
    payment_day INTEGER CHECK (payment_day BETWEEN 1 AND 31),
    pay_from_id TEXT REFERENCES accounts(id),
    CHECK (pay_from_id IS NULL OR pay_from_id <> account_id)
) STRICT;
CREATE TRIGGER credit_profile_kind BEFORE INSERT ON credit_profiles
WHEN NOT EXISTS (SELECT 1 FROM accounts WHERE id = NEW.account_id AND kind IN ('credit_card','pay_later'))
BEGIN
    SELECT RAISE(ABORT, 'credit profile needs a credit account');
END;

CREATE TABLE credit_statements (
    id TEXT PRIMARY KEY,
    account_id TEXT NOT NULL REFERENCES credit_profiles(account_id),
    closes_on TEXT NOT NULL CHECK (date(closes_on,'+0 days') IS closes_on),
    due_on TEXT NOT NULL CHECK (date(due_on,'+0 days') IS due_on AND due_on >= closes_on),
    reported_minor INTEGER NOT NULL,
    UNIQUE (account_id, closes_on)
) STRICT;

-- A person-to-person loan is a receivable or a payable, never both.
-- Each plan covers one debt/claim. Multiple plans may share a card.
CREATE TABLE debt_plans (
    id TEXT PRIMARY KEY,
    account_id TEXT NOT NULL REFERENCES accounts(id),
    counterparty_id TEXT REFERENCES parties(id),
    name TEXT NOT NULL CHECK (length(trim(name)) > 0),
    origin_id TEXT REFERENCES transactions(id),
    pay_from_id TEXT REFERENCES accounts(id),
    remind_days_before INTEGER CHECK (remind_days_before >= 0),
    reserve_mode TEXT NOT NULL CHECK (reserve_mode IN ('current_period','next_periods','full_principal')),
    reserve_periods INTEGER,
    CHECK ((reserve_mode = 'next_periods' AND reserve_periods IS NOT NULL AND reserve_periods > 0)
        OR (reserve_mode <> 'next_periods' AND reserve_periods IS NULL)),
    CHECK (pay_from_id IS NULL OR account_id <> pay_from_id)
) STRICT;
CREATE INDEX debt_by_account ON debt_plans(account_id);

CREATE TRIGGER plan_account_guard BEFORE INSERT ON debt_plans
WHEN NOT EXISTS (
    SELECT 1 FROM accounts WHERE id = NEW.account_id AND (
        kind IN ('credit_card','pay_later','consumer_loan')
        OR (kind IN ('receivable','personal_payable') AND EXISTS (
            SELECT 1 FROM parties WHERE id = NEW.counterparty_id AND kind = 'person'
        ))
    )
)
BEGIN
    SELECT RAISE(ABORT, 'invalid debt account or missing counterparty');
END;

-- A row represents one installment or one non-installment amount due.
-- NULL due_on is an unscheduled personal loan and must not be silently discarded.
CREATE TABLE installments (
    id TEXT PRIMARY KEY,
    plan_id TEXT NOT NULL REFERENCES debt_plans(id),
    sequence INTEGER NOT NULL CHECK (sequence > 0),
    due_on TEXT CHECK (due_on IS NULL OR date(due_on,'+0 days') IS due_on),
    statement_id TEXT REFERENCES credit_statements(id),
    principal_minor INTEGER NOT NULL CHECK (principal_minor >= 0),
    interest_minor INTEGER NOT NULL DEFAULT 0 CHECK (interest_minor >= 0),
    fee_minor INTEGER NOT NULL DEFAULT 0 CHECK (fee_minor >= 0),
    CHECK (principal_minor > 0 OR interest_minor > 0 OR fee_minor > 0),
    UNIQUE (plan_id, sequence)
) STRICT;
CREATE INDEX payments_by_due ON installments(due_on, plan_id);
CREATE INDEX payments_by_statement ON installments(statement_id) WHERE statement_id IS NOT NULL;

-- A lender can waive future interest or add an early closing charge after a
-- partial payment. Preserve the original schedule and the lender's corrections.
CREATE TABLE installment_adjustments (
    id TEXT PRIMARY KEY,
    operation_id TEXT NOT NULL REFERENCES operations(id),
    installment_id TEXT NOT NULL REFERENCES installments(id),
    component TEXT NOT NULL CHECK (component IN ('interest','fee')),
    amount_minor INTEGER NOT NULL CHECK (amount_minor <> 0 AND amount_minor > -9223372036854775808),
    reason TEXT NOT NULL CHECK (length(trim(reason)) > 0),
    UNIQUE (operation_id, installment_id, component)
) STRICT;
CREATE INDEX adjustments_by_period ON installment_adjustments(installment_id);

CREATE TABLE postings (
    id TEXT PRIMARY KEY CHECK (length(trim(id)) > 0),
    transaction_id TEXT NOT NULL REFERENCES transactions(id),
    account_id TEXT NOT NULL REFERENCES accounts(id),
    amount_minor INTEGER NOT NULL CHECK (amount_minor <> 0 AND amount_minor > -9223372036854775808),
    installment_id TEXT REFERENCES installments(id),
    component TEXT CHECK (component IN ('principal','interest','fee')),
    reverses_id TEXT REFERENCES postings(id),
    CHECK ((installment_id IS NULL) = (component IS NULL)),
    CHECK (reverses_id IS NULL OR reverses_id <> id),
    UNIQUE (transaction_id, reverses_id)
) STRICT;
CREATE INDEX postings_by_account ON postings(account_id, transaction_id);
CREATE INDEX postings_by_installment ON postings(installment_id, component) WHERE installment_id IS NOT NULL;

-- Classification is editable independently of immutable journal amounts.
CREATE TABLE posting_details (
    posting_id TEXT PRIMARY KEY REFERENCES postings(id),
    category_id TEXT REFERENCES categories(id),
    project_id TEXT REFERENCES projects(id),
    manually_locked INTEGER NOT NULL DEFAULT 0 CHECK (manually_locked IN (0,1)),
    operation_id TEXT NOT NULL REFERENCES operations(id)
) STRICT;
CREATE INDEX details_by_category ON posting_details(category_id);
CREATE INDEX details_by_project ON posting_details(project_id);
CREATE TABLE posting_tags (
    posting_id TEXT NOT NULL REFERENCES postings(id),
    tag_id TEXT NOT NULL REFERENCES tags(id),
    PRIMARY KEY (posting_id, tag_id)
) STRICT;
CREATE INDEX tags_by_tag ON posting_tags(tag_id, posting_id);

-- 5. Source records are evidence. Neither they nor statement totals count as spending.
CREATE TABLE source_events (
    id TEXT PRIMARY KEY,
    provider TEXT NOT NULL CHECK (length(trim(provider)) > 0),
    source_scope TEXT NOT NULL CHECK (length(trim(source_scope)) > 0),
    event_type TEXT NOT NULL CHECK (event_type IN (
        'payment','debit','credit','refund','repayment','transfer','hold','release','other'
    )),
    external_id TEXT CHECK (length(trim(external_id)) > 0),
    received_at INTEGER NOT NULL,
    occurred_at INTEGER,
    amount_minor INTEGER CHECK (amount_minor > 0),
    direction TEXT CHECK (direction IN ('in','out')),
    account_id TEXT REFERENCES accounts(id),
    merchant_hint TEXT,
    state TEXT NOT NULL DEFAULT 'pending' CHECK (state IN ('pending','accepted','conflict','ignored','failed')),
    conflicts_with TEXT REFERENCES source_events(id),
    CHECK (conflicts_with IS NULL OR (conflicts_with <> id AND state IN ('conflict','ignored')))
) STRICT;
-- A conflicting payload can be retained without overwriting the first observation.
-- No reliable ID means no uniqueness guess based on time or price.
CREATE UNIQUE INDEX source_identity ON source_events(provider, source_scope, event_type, external_id)
    WHERE external_id IS NOT NULL AND conflicts_with IS NULL;
CREATE INDEX events_pending ON source_events(state, received_at DESC);
CREATE INDEX event_candidates ON source_events(account_id, amount_minor, occurred_at);

CREATE TABLE source_links (
    id TEXT PRIMARY KEY,
    event_id TEXT NOT NULL REFERENCES source_events(id),
    transaction_id TEXT NOT NULL REFERENCES transactions(id),
    operation_id TEXT NOT NULL REFERENCES operations(id),
    unlinked_by TEXT REFERENCES operations(id),
    CHECK (unlinked_by IS NULL OR unlinked_by <> operation_id)
) STRICT;
CREATE UNIQUE INDEX event_active_link ON source_links(event_id) WHERE unlinked_by IS NULL;
CREATE INDEX evidence_by_transaction ON source_links(transaction_id);

CREATE TABLE import_batches (
    id TEXT PRIMARY KEY,
    operation_id TEXT NOT NULL UNIQUE REFERENCES operations(id),
    provider TEXT NOT NULL,
    undone_by TEXT REFERENCES operations(id)
) STRICT;
CREATE TABLE batch_events (
    batch_id TEXT NOT NULL REFERENCES import_batches(id),
    event_id TEXT NOT NULL REFERENCES source_events(id),
    disposition TEXT NOT NULL CHECK (disposition IN ('added','matched','duplicate','conflict','ignored')),
    PRIMARY KEY (batch_id, event_id)
) STRICT;
CREATE INDEX batches_by_event ON batch_events(event_id);

CREATE TABLE balance_checks (
    id TEXT PRIMARY KEY,
    account_id TEXT NOT NULL REFERENCES accounts(id),
    as_of INTEGER NOT NULL,
    observed_minor INTEGER NOT NULL,
    ledger_minor INTEGER NOT NULL,
    source_scope TEXT NOT NULL,
    confirmed_at INTEGER,
    UNIQUE (account_id, source_scope, as_of)
) STRICT;
CREATE TABLE holds (
    id TEXT PRIMARY KEY,
    account_id TEXT NOT NULL REFERENCES accounts(id),
    amount_minor INTEGER NOT NULL CHECK (amount_minor > 0),
    event_id TEXT UNIQUE REFERENCES source_events(id),
    started_at INTEGER NOT NULL,
    ended_at INTEGER CHECK (ended_at >= started_at),
    settled_by TEXT REFERENCES transactions(id),
    CHECK (settled_by IS NULL OR ended_at IS NOT NULL)
) STRICT;
CREATE INDEX active_holds ON holds(account_id) WHERE ended_at IS NULL;

-- 6. Scheduled non-debt items, budgets, wishes and debt reserves are distinct.
CREATE TABLE cash_commitments (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    direction TEXT NOT NULL CHECK (direction IN ('in','out')),
    account_id TEXT REFERENCES accounts(id),
    due_on TEXT NOT NULL CHECK (date(due_on,'+0 days') IS due_on),
    amount_minor INTEGER NOT NULL CHECK (amount_minor > 0),
    settled_by TEXT REFERENCES transactions(id),
    cancelled_at INTEGER,
    CHECK (settled_by IS NULL OR cancelled_at IS NULL)
) STRICT;
CREATE INDEX commitments_due ON cash_commitments(due_on)
    WHERE settled_by IS NULL AND cancelled_at IS NULL;

CREATE TABLE budgets (
    id TEXT PRIMARY KEY,
    starts_on TEXT NOT NULL CHECK (date(starts_on,'+0 days') IS starts_on),
    ends_on TEXT NOT NULL CHECK (date(ends_on,'+0 days') IS ends_on AND ends_on >= starts_on),
    limit_minor INTEGER NOT NULL CHECK (limit_minor > 0),
    category_id TEXT REFERENCES categories(id),
    project_id TEXT REFERENCES projects(id)
) STRICT;

CREATE TABLE planning_preferences (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    next_payday TEXT CHECK (next_payday IS NULL OR date(next_payday,'+0 days') IS next_payday),
    daily_floor_minor INTEGER CHECK (daily_floor_minor >= 0),
    monthly_floor_minor INTEGER CHECK (monthly_floor_minor >= 0),
    CHECK (daily_floor_minor IS NULL OR monthly_floor_minor IS NULL)
) STRICT;

-- Amounts here are earmarks, not financial postings. A negative row releases prior funds.
CREATE TABLE reserve_events (
    id TEXT PRIMARY KEY,
    operation_id TEXT NOT NULL REFERENCES operations(id),
    purpose TEXT NOT NULL CHECK (purpose IN ('emergency','goal','debt')),
    goal_id TEXT REFERENCES goals(id),
    plan_id TEXT REFERENCES debt_plans(id),
    amount_minor INTEGER NOT NULL CHECK (amount_minor <> 0 AND amount_minor > -9223372036854775808),
    transaction_id TEXT REFERENCES transactions(id),
    cycle_start TEXT CHECK (cycle_start IS NULL OR date(cycle_start,'+0 days') IS cycle_start),
    CHECK ((purpose = 'goal') = (goal_id IS NOT NULL)),
    CHECK ((purpose = 'debt') = (plan_id IS NOT NULL))
) STRICT;
CREATE INDEX reserves_by_goal ON reserve_events(goal_id);
CREATE INDEX reserves_by_debt ON reserve_events(plan_id);
CREATE INDEX reserves_by_operation ON reserve_events(operation_id, cycle_start);
CREATE UNIQUE INDEX one_goal_event_per_command ON reserve_events(operation_id, goal_id) WHERE purpose = 'goal';
CREATE UNIQUE INDEX one_debt_event_per_command ON reserve_events(operation_id, plan_id) WHERE purpose = 'debt';
CREATE UNIQUE INDEX one_emergency_event_per_command ON reserve_events(operation_id) WHERE purpose = 'emergency';

-- 7. Query surfaces. A missing opening balance remains unknown, not zero.
CREATE VIEW v_posted_lines AS
SELECT p.*, t.business_day, t.occurred_at, t.kind AS transaction_kind, t.party_id,
       a.kind AS account_kind
FROM postings p
JOIN transactions t ON t.id = p.transaction_id AND t.status = 'posted'
JOIN accounts a ON a.id = p.account_id;

CREATE VIEW v_account_balances AS
SELECT a.id AS account_id, a.kind, a.is_spendable,
       CASE
           WHEN a.known_from IS NULL AND a.kind NOT IN ('income','expense','equity','suspense') THEN NULL
           WHEN a.kind IN ('credit_card','pay_later','personal_payable','consumer_loan','income','equity')
                THEN -COALESCE(sum(p.amount_minor),0)
           ELSE COALESCE(sum(p.amount_minor),0)
       END AS balance_minor
FROM accounts a LEFT JOIN v_posted_lines p ON p.account_id = a.id
    AND (a.known_from IS NULL OR p.business_day >= a.known_from
         OR a.kind IN ('income','expense','equity','suspense'))
GROUP BY a.id;

-- Count each hold once even if the account has many postings. A missing balance
-- or an empty selection cannot yield a reliable spending projection.
CREATE VIEW v_available_cash AS
SELECT count(*) AS account_count, count(*) - count(b.balance_minor) AS unknown_count,
       COALESCE(sum(h.held_minor),0) AS held_minor,
       CASE WHEN count(*) = count(b.balance_minor)
            THEN sum(b.balance_minor - COALESCE(h.held_minor,0)) END AS cash_minor
FROM v_account_balances b JOIN accounts a ON a.id = b.account_id
LEFT JOIN (
    SELECT account_id, sum(amount_minor) AS held_minor FROM holds
    WHERE ended_at IS NULL GROUP BY account_id
) h ON h.account_id = b.account_id
WHERE b.is_spendable = 1 AND a.archived_at IS NULL;

CREATE VIEW v_installment_balances AS
SELECT i.id AS installment_id, i.plan_id, d.account_id, i.sequence, i.due_on, i.statement_id,
       CASE WHEN a.kind = 'receivable' THEN 'in' ELSE 'out' END AS direction,
       i.principal_minor - COALESCE(sum(p.amount_minor) FILTER (WHERE p.component = 'principal'),0)
          * CASE WHEN a.kind = 'receivable' THEN -1 ELSE 1 END AS principal_minor,
       i.interest_minor + COALESCE(adj.interest_delta,0)
          - COALESCE(sum(p.amount_minor) FILTER (WHERE p.component = 'interest'),0)
          * CASE WHEN a.kind = 'receivable' THEN -1 ELSE 1 END AS interest_minor,
       i.fee_minor + COALESCE(adj.fee_delta,0)
          - COALESCE(sum(p.amount_minor) FILTER (WHERE p.component = 'fee'),0)
          * CASE WHEN a.kind = 'receivable' THEN -1 ELSE 1 END AS fee_minor
FROM installments i JOIN debt_plans d ON d.id = i.plan_id
JOIN accounts a ON a.id = d.account_id
LEFT JOIN (
    SELECT installment_id, sum(amount_minor) FILTER (WHERE component = 'interest') AS interest_delta,
           sum(amount_minor) FILTER (WHERE component = 'fee') AS fee_delta
    FROM installment_adjustments GROUP BY installment_id
) adj ON adj.installment_id = i.id
LEFT JOIN v_posted_lines p ON p.installment_id = i.id
GROUP BY i.id;

CREATE VIEW v_reserves AS
SELECT purpose, goal_id, plan_id, sum(amount_minor) AS reserved_minor
FROM reserve_events GROUP BY purpose, goal_id, plan_id;

-- Fail closed if confirmed principal on account and unpaid scheduled principal diverge.
-- This detects gaps; it never creates a transaction or an imaginary installment.
CREATE VIEW v_debt_coverage AS
SELECT b.account_id, b.kind, b.balance_minor, COALESCE(sum(i.principal_minor),0) AS scheduled_minor,
       b.balance_minor - COALESCE(sum(i.principal_minor),0) AS difference_minor
FROM v_account_balances b LEFT JOIN v_installment_balances i ON i.account_id = b.account_id
WHERE b.kind IN ('credit_card','pay_later','consumer_loan','personal_payable','receivable')
GROUP BY b.account_id;

-- 8. Posted money is immutable. Corrections use a new, opposite journal.
CREATE TRIGGER journal_start_draft BEFORE INSERT ON transactions
WHEN NEW.status <> 'draft' OR EXISTS (SELECT 1 FROM transactions WHERE id = NEW.id AND status = 'posted')
BEGIN
    SELECT RAISE(ABORT, 'new journal must be a draft');
END;

CREATE TRIGGER posted_header_update BEFORE UPDATE ON transactions
WHEN OLD.status = 'posted' OR OLD.id <> NEW.id
BEGIN
    SELECT RAISE(ABORT, 'immutable journal or identity');
END;
CREATE TRIGGER posted_header_delete BEFORE DELETE ON transactions
WHEN OLD.status = 'posted'
BEGIN
    SELECT RAISE(ABORT, 'posted journals cannot be deleted');
END;

CREATE TRIGGER line_insert_guard BEFORE INSERT ON postings
WHEN EXISTS (SELECT 1 FROM transactions WHERE id = NEW.transaction_id AND status = 'posted')
  OR EXISTS (SELECT 1 FROM v_posted_lines WHERE id = NEW.id)
BEGIN
    SELECT RAISE(ABORT, 'cannot add to a posted journal');
END;
CREATE TRIGGER line_update_guard BEFORE UPDATE ON postings
WHEN OLD.id <> NEW.id
  OR EXISTS (SELECT 1 FROM transactions WHERE id IN (OLD.transaction_id, NEW.transaction_id) AND status = 'posted')
BEGIN
    SELECT RAISE(ABORT, 'cannot edit or reparent a posted line');
END;
CREATE TRIGGER line_delete_guard BEFORE DELETE ON postings
WHEN EXISTS (SELECT 1 FROM transactions WHERE id = OLD.transaction_id AND status = 'posted')
BEGIN
    SELECT RAISE(ABORT, 'cannot delete a posted line');
END;

CREATE TRIGGER validate_journal BEFORE UPDATE OF status ON transactions
WHEN OLD.status = 'draft' AND NEW.status = 'posted'
BEGIN
    SELECT RAISE(ABORT, 'a metadata or reservation grant cannot post money')
    WHERE EXISTS (
        SELECT 1 FROM operations WHERE id = NEW.operation_id
        AND (actor = 'agent' OR grant_id IS NOT NULL OR action IN ('classify','match','reserve','release'))
    );
    SELECT RAISE(ABORT, 'journal requires different accounts and zero net fen')
    WHERE NOT EXISTS (
        SELECT 1 FROM postings WHERE transaction_id = NEW.id
        GROUP BY transaction_id HAVING count(DISTINCT account_id) >= 2 AND sum(amount_minor) = 0
    );
    SELECT RAISE(ABORT, 'related journal must be posted')
    WHERE NEW.related_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM transactions WHERE id = NEW.related_id AND status = 'posted'
    );
    SELECT RAISE(ABORT, 'the original journal is already reversed')
    WHERE NEW.kind IN ('refund','reclassification') AND EXISTS (
        SELECT 1 FROM transactions WHERE kind = 'reversal' AND status = 'posted' AND related_id = NEW.related_id
    );
    SELECT RAISE(ABORT, 'reverse dependent corrections first')
    WHERE NEW.kind = 'reversal' AND EXISTS (
        SELECT 1 FROM transactions t WHERE t.related_id = NEW.related_id AND t.status = 'posted'
        AND t.kind IN ('refund','reclassification') AND NOT EXISTS (
            SELECT 1 FROM transactions r WHERE r.kind = 'reversal' AND r.status = 'posted' AND r.related_id = t.id
        )
    );
    SELECT RAISE(ABORT, 'reversal link requires a reversal')
    WHERE NEW.kind <> 'reversal' AND EXISTS (
        SELECT 1 FROM postings WHERE transaction_id = NEW.id AND reverses_id IS NOT NULL
    );
    SELECT RAISE(ABORT, 'reversal must exactly offset each original line')
    WHERE NEW.kind = 'reversal' AND (
        EXISTS (SELECT 1 FROM transactions WHERE id = NEW.related_id AND kind = 'reversal')
        OR (SELECT count(*) FROM postings WHERE transaction_id = NEW.id)
            <> (SELECT count(*) FROM postings WHERE transaction_id = NEW.related_id)
        OR EXISTS (
            SELECT 1 FROM postings p LEFT JOIN postings original ON original.id = p.reverses_id
            WHERE p.transaction_id = NEW.id AND (
                original.id IS NULL OR original.transaction_id <> NEW.related_id
                OR p.account_id <> original.account_id OR p.amount_minor <> -original.amount_minor
                OR p.installment_id IS NOT original.installment_id OR p.component IS NOT original.component
            )
        )
    );

    -- Each settlement component is an actual posting, never a parallel amount to add.
    SELECT RAISE(ABORT, 'settlement must match its direction, account and component')
    WHERE NEW.kind <> 'reversal' AND EXISTS (
        SELECT 1 FROM postings p JOIN installments i ON i.id = p.installment_id
        JOIN debt_plans d ON d.id = i.plan_id JOIN accounts a ON a.id = d.account_id
        JOIN accounts posted_account ON posted_account.id = p.account_id
        WHERE p.transaction_id = NEW.id AND (
            (a.kind = 'receivable' AND (NEW.kind <> 'collection' OR p.amount_minor >= 0))
            OR (a.kind <> 'receivable' AND (NEW.kind <> 'repayment' OR p.amount_minor <= 0))
            OR (p.component = 'principal' AND p.account_id <> d.account_id)
            OR (p.component <> 'principal' AND posted_account.kind <>
                CASE WHEN a.kind = 'receivable' THEN 'income' ELSE 'expense' END)
        )
    );
    SELECT RAISE(ABORT, 'settlement needs allocated principal, interest or fee')
    WHERE NEW.kind IN ('repayment','collection') AND (
        NOT EXISTS (SELECT 1 FROM postings WHERE transaction_id = NEW.id AND installment_id IS NOT NULL)
        OR EXISTS (
            SELECT 1 FROM postings p JOIN accounts a ON p.account_id = a.id
            WHERE p.transaction_id = NEW.id AND p.installment_id IS NULL AND (
                a.kind NOT IN ('bank','wallet','cash','cash_fund')
                OR (NEW.kind = 'repayment' AND p.amount_minor > 0)
                OR (NEW.kind = 'collection' AND p.amount_minor < 0)
            )
        )
    );
END;

-- A pending transfer moves money once. Its resolution clears the original
-- suspense line in full. Undo that resolution before committing a different one.
CREATE TRIGGER validate_pending BEFORE UPDATE OF status ON transactions
WHEN NEW.status = 'posted' AND NEW.kind IN ('pending_transfer','reclassification')
BEGIN
    SELECT RAISE(ABORT, 'exactly one suspense line required')
    WHERE (SELECT count(*) FROM postings p JOIN accounts a ON a.id = p.account_id
           WHERE p.transaction_id = NEW.id AND a.kind = 'suspense') <> 1;
    SELECT RAISE(ABORT, 'pending transfers only move cash into or out of suspense')
    WHERE NEW.kind = 'pending_transfer' AND EXISTS (
        SELECT 1 FROM postings p JOIN accounts a ON a.id = p.account_id
        WHERE p.transaction_id = NEW.id AND a.kind NOT IN ('suspense','bank','cash','wallet','cash_fund')
    );
    SELECT RAISE(ABORT, 'resolution must clear suspense without touching original funds')
    WHERE NEW.kind = 'reclassification' AND (
        NOT EXISTS (
            SELECT 1 FROM v_posted_lines origin JOIN postings p ON p.account_id = origin.account_id
            WHERE origin.transaction_id = NEW.related_id AND origin.transaction_kind = 'pending_transfer'
            AND origin.account_kind = 'suspense' AND p.transaction_id = NEW.id
            AND p.amount_minor = -origin.amount_minor
        ) OR EXISTS (
            SELECT 1 FROM v_posted_lines origin JOIN postings p ON p.account_id = origin.account_id
            WHERE origin.transaction_id = NEW.related_id AND origin.account_kind <> 'suspense'
            AND p.transaction_id = NEW.id
        ) OR EXISTS (
            SELECT 1 FROM transactions t WHERE t.related_id = NEW.related_id
            AND t.kind = 'reclassification' AND t.status = 'posted' AND NOT EXISTS (
                SELECT 1 FROM transactions r WHERE r.related_id = t.id AND r.kind = 'reversal' AND r.status = 'posted'
            )
        )
    );
END;

-- Refunds reduce actual expense. Retried or split refunds must never return
-- more than the original expense account's sum, even across several commands.
CREATE TRIGGER validate_refund BEFORE UPDATE OF status ON transactions
WHEN NEW.status = 'posted' AND NEW.kind = 'refund'
BEGIN
    SELECT RAISE(ABORT, 'refund needs an original expense and a return destination')
    WHERE NOT EXISTS (
        SELECT 1 FROM transactions WHERE id = NEW.related_id AND kind IN ('expense','reclassification')
    ) OR EXISTS (
        SELECT 1 FROM postings p JOIN accounts a ON a.id = p.account_id
        WHERE p.transaction_id = NEW.id AND (
            (a.kind = 'expense' AND p.amount_minor >= 0)
            OR (a.kind <> 'expense' AND (a.kind NOT IN (
                'bank','cash','wallet','cash_fund','stored_value','credit_card','pay_later','consumer_loan'
            ) OR p.amount_minor <= 0))
        )
    );
    SELECT RAISE(ABORT, 'refund exceeds the original expense')
    WHERE EXISTS (
        SELECT 1 FROM postings p JOIN accounts a ON a.id = p.account_id
        WHERE p.transaction_id = NEW.id AND a.kind = 'expense'
        GROUP BY p.account_id HAVING -sum(p.amount_minor) > COALESCE((
            SELECT sum(q.amount_minor) FROM v_posted_lines q JOIN transactions t ON t.id = q.transaction_id
            WHERE q.account_id = p.account_id AND (
                t.id = NEW.related_id OR (t.kind = 'refund' AND t.related_id = NEW.related_id AND NOT EXISTS (
                    SELECT 1 FROM transactions r WHERE r.related_id = t.id AND r.status = 'posted' AND r.kind = 'reversal'
                ))
            )
        ),0)
    );
END;

CREATE TRIGGER prevent_overpayment AFTER UPDATE OF status ON transactions
WHEN NEW.status = 'posted' AND NEW.kind IN ('repayment','collection','reversal')
BEGIN
    SELECT RAISE(ABORT, 'settlement exceeds remaining amount')
    WHERE EXISTS (
        SELECT 1 FROM v_installment_balances WHERE installment_id IN (
            SELECT installment_id FROM postings WHERE transaction_id = NEW.id
        ) AND (principal_minor < 0 OR interest_minor < 0 OR fee_minor < 0)
    );
END;

CREATE TRIGGER account_class_guard BEFORE UPDATE OF kind ON accounts
WHEN OLD.kind <> NEW.kind
BEGIN
    SELECT RAISE(ABORT, 'retire the old account instead of changing its class');
END;
CREATE TRIGGER retain_account BEFORE DELETE ON accounts
BEGIN
    SELECT RAISE(ABORT, 'archive instead of replacing an account');
END;
CREATE TRIGGER retain_category BEFORE DELETE ON categories
BEGIN
    SELECT RAISE(ABORT, 'archive instead of replacing a category');
END;
CREATE TRIGGER retain_party BEFORE DELETE ON parties
BEGIN
    SELECT RAISE(ABORT, 'archive instead of replacing a party');
END;
CREATE TRIGGER party_kind_guard BEFORE UPDATE OF kind ON parties
WHEN OLD.kind <> NEW.kind
BEGIN
    SELECT RAISE(ABORT, 'party kind cannot change');
END;

CREATE TRIGGER statement_account_guard BEFORE UPDATE OF account_id ON credit_statements
WHEN OLD.account_id <> NEW.account_id
BEGIN
    SELECT RAISE(ABORT, 'statement account cannot change');
END;
CREATE TRIGGER profile_account_guard BEFORE UPDATE OF account_id ON credit_profiles
WHEN OLD.account_id <> NEW.account_id
BEGIN
    SELECT RAISE(ABORT, 'credit account cannot change');
END;
CREATE TRIGGER plan_identity_guard BEFORE UPDATE OF account_id, counterparty_id ON debt_plans
WHEN OLD.account_id <> NEW.account_id OR OLD.counterparty_id IS NOT NEW.counterparty_id
BEGIN
    SELECT RAISE(ABORT, 'plan ownership cannot change');
END;
CREATE TRIGGER retain_plan BEFORE DELETE ON debt_plans
WHEN EXISTS (SELECT 1 FROM installments WHERE plan_id = OLD.id)
    OR EXISTS (SELECT 1 FROM reserve_events WHERE plan_id = OLD.id)
BEGIN
    SELECT RAISE(ABORT, 'cannot replace a plan with periods or savings');
END;
CREATE TRIGGER retain_statement BEFORE DELETE ON credit_statements
WHEN EXISTS (SELECT 1 FROM installments WHERE statement_id = OLD.id)
BEGIN
    SELECT RAISE(ABORT, 'cannot replace a linked statement');
END;

CREATE TRIGGER installment_insert_guard BEFORE INSERT ON installments
BEGIN
    SELECT RAISE(ABORT, 'statement account mismatch')
    WHERE NEW.statement_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM credit_statements s JOIN debt_plans d ON d.account_id = s.account_id
        WHERE s.id = NEW.statement_id AND d.id = NEW.plan_id
    );
    SELECT RAISE(ABORT, 'only personal loans may be unscheduled')
    WHERE NEW.due_on IS NULL AND NOT EXISTS (
        SELECT 1 FROM debt_plans d JOIN accounts a ON a.id = d.account_id
        WHERE d.id = NEW.plan_id AND a.kind IN ('receivable','personal_payable')
    );
END;
CREATE TRIGGER installment_update_guard BEFORE UPDATE ON installments
BEGIN
    SELECT RAISE(ABORT, 'plan identity cannot change')
    WHERE OLD.plan_id <> NEW.plan_id OR OLD.sequence <> NEW.sequence;
    SELECT RAISE(ABORT, 'cannot rewrite a settled installment')
    WHERE (OLD.principal_minor <> NEW.principal_minor OR OLD.interest_minor <> NEW.interest_minor
        OR OLD.fee_minor <> NEW.fee_minor OR OLD.due_on IS NOT NEW.due_on)
        AND (EXISTS (SELECT 1 FROM v_posted_lines WHERE installment_id = OLD.id)
            OR EXISTS (SELECT 1 FROM installment_adjustments WHERE installment_id = OLD.id));
    SELECT RAISE(ABORT, 'statement account mismatch')
    WHERE NEW.statement_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM credit_statements s JOIN debt_plans d ON d.account_id = s.account_id
        WHERE s.id = NEW.statement_id AND d.id = NEW.plan_id
    );
    SELECT RAISE(ABORT, 'only personal loans may be unscheduled')
    WHERE NEW.due_on IS NULL AND NOT EXISTS (
        SELECT 1 FROM debt_plans d JOIN accounts a ON a.id = d.account_id
        WHERE d.id = NEW.plan_id AND a.kind IN ('receivable','personal_payable')
    );
END;

CREATE TRIGGER retain_settled_period BEFORE DELETE ON installments
WHEN EXISTS (SELECT 1 FROM v_posted_lines WHERE installment_id = OLD.id)
    OR EXISTS (SELECT 1 FROM installment_adjustments WHERE installment_id = OLD.id)
BEGIN
    SELECT RAISE(ABORT, 'cannot replace a settled installment');
END;

CREATE TRIGGER check_adjustment AFTER INSERT ON installment_adjustments
BEGIN
    SELECT RAISE(ABORT, 'adjustment requires a confirmed plan operation')
    WHERE NOT EXISTS (
        SELECT 1 FROM operations WHERE id = NEW.operation_id AND actor = 'user'
        AND grant_id IS NULL AND action IN ('plan','record','reconcile','undo')
    );
    SELECT RAISE(ABORT, 'waiver exceeds remaining charges')
    WHERE EXISTS (
        SELECT 1 FROM v_installment_balances WHERE installment_id = NEW.installment_id
            AND (interest_minor < 0 OR fee_minor < 0)
    );
END;
CREATE TRIGGER adjustment_no_update BEFORE UPDATE ON installment_adjustments
BEGIN
    SELECT RAISE(ABORT, 'append an opposite adjustment instead');
END;
CREATE TRIGGER adjustment_no_delete BEFORE DELETE ON installment_adjustments
BEGIN
    SELECT RAISE(ABORT, 'append an opposite adjustment instead');
END;

-- 9. Evidence links are historical. Unlinking never deletes a payment.
CREATE TRIGGER link_source BEFORE INSERT ON source_links
WHEN NEW.unlinked_by IS NOT NULL
  OR NOT EXISTS (SELECT 1 FROM transactions WHERE id = NEW.transaction_id AND status = 'posted')
  OR NOT EXISTS (SELECT 1 FROM source_events WHERE id = NEW.event_id AND state = 'accepted')
BEGIN
    SELECT RAISE(ABORT, 'only accepted evidence can link to a posted journal');
END;
CREATE TRIGGER unlink_source BEFORE UPDATE ON source_links
WHEN OLD.unlinked_by IS NOT NULL OR NEW.unlinked_by IS NULL OR NEW.id <> OLD.id
    OR NEW.event_id <> OLD.event_id OR NEW.transaction_id <> OLD.transaction_id
    OR NEW.operation_id <> OLD.operation_id
BEGIN
    SELECT RAISE(ABORT, 'close source link before creating another');
END;
CREATE TRIGGER retain_source_link BEFORE DELETE ON source_links
BEGIN
    SELECT RAISE(ABORT, 'unlink instead of deleting evidence links');
END;
CREATE TRIGGER protect_source BEFORE UPDATE ON source_events
WHEN OLD.provider <> NEW.provider OR OLD.source_scope <> NEW.source_scope
    OR OLD.external_id IS NOT NEW.external_id OR OLD.event_type <> NEW.event_type
    OR OLD.conflicts_with IS NOT NEW.conflicts_with
    OR (OLD.amount_minor IS NOT NULL AND OLD.amount_minor IS NOT NEW.amount_minor)
    OR (OLD.direction IS NOT NULL AND OLD.direction IS NOT NEW.direction)
    OR (NEW.state <> 'accepted' AND EXISTS (
        SELECT 1 FROM source_links WHERE event_id = OLD.id AND unlinked_by IS NULL
    ))
BEGIN
    SELECT RAISE(ABORT, 'retain conflicting evidence separately');
END;
CREATE TRIGGER retain_evidence BEFORE DELETE ON source_events
BEGIN
    SELECT RAISE(ABORT, 'retain the original evidence');
END;

-- 10. Reservations never change balances. Grant cycles are resolved by the application.
CREATE TRIGGER retain_goal BEFORE DELETE ON goals
BEGIN
    SELECT RAISE(ABORT, 'cancel instead of replacing a goal');
END;
CREATE TRIGGER goal_target_guard BEFORE UPDATE OF target_minor, status ON goals
WHEN EXISTS (
    SELECT 1 FROM v_reserves WHERE goal_id = OLD.id AND reserved_minor > 0
        AND (reserved_minor > NEW.target_minor OR NEW.status NOT IN ('saving','paused'))
)
BEGIN
    SELECT RAISE(ABORT, 'release or reassign excess savings before changing the goal');
END;

CREATE TRIGGER reserve_guard BEFORE INSERT ON reserve_events
BEGIN
    SELECT RAISE(ABORT, 'reserve would be negative') WHERE NEW.amount_minor < 0
      AND -NEW.amount_minor > COALESCE((
          SELECT reserved_minor FROM v_reserves
          WHERE purpose = NEW.purpose AND goal_id IS NEW.goal_id AND plan_id IS NEW.plan_id
      ),0);
    SELECT RAISE(ABORT, 'cannot fund this goal beyond the target')
    WHERE NEW.purpose = 'goal' AND NEW.amount_minor > 0 AND NOT EXISTS (
        SELECT 1 FROM goals g WHERE g.id = NEW.goal_id AND g.status = 'saving'
        AND NEW.amount_minor <= g.target_minor - COALESCE((
            SELECT reserved_minor FROM v_reserves WHERE goal_id = g.id
        ),0)
    );
    SELECT RAISE(ABORT, 'cannot reserve for a receivable or above the remaining debt')
    WHERE NEW.purpose = 'debt' AND NEW.amount_minor > 0 AND NEW.amount_minor >
        COALESCE((SELECT sum(principal_minor + interest_minor + fee_minor)
                  FROM v_installment_balances WHERE plan_id = NEW.plan_id AND direction = 'out'),0)
        - COALESCE((SELECT reserved_minor FROM v_reserves WHERE plan_id = NEW.plan_id),0);

    SELECT RAISE(ABORT, 'automatic allocation requires a valid scoped grant and sufficient allowance')
    WHERE NOT EXISTS (
        SELECT 1 FROM operations o LEFT JOIN grants g ON g.id = o.grant_id
        WHERE o.id = NEW.operation_id AND (
          o.actor = 'user' OR (
            NEW.purpose = 'goal' AND NEW.cycle_start IS NOT NULL AND g.goal_id = NEW.goal_id
            AND g.revoked_at IS NULL AND g.granted_at <= o.created_at AND g.action = o.action
            AND ((g.action = 'reserve' AND NEW.amount_minor > 0)
              OR (g.action = 'release' AND NEW.amount_minor < 0
                AND EXISTS (SELECT 1 FROM goals WHERE id = NEW.goal_id AND priority = 'low')))
            AND (g.max_per_action_minor IS NULL OR abs(NEW.amount_minor) <= g.max_per_action_minor)
            AND (g.max_per_cycle_minor IS NULL OR abs(NEW.amount_minor) <= g.max_per_cycle_minor -
              COALESCE((SELECT sum(abs(r.amount_minor)) FROM reserve_events r
                        JOIN operations prev ON prev.id = r.operation_id
                        WHERE prev.grant_id = g.id AND r.cycle_start = NEW.cycle_start),0))
          )
        )
    );
END;
CREATE TRIGGER reserve_no_update BEFORE UPDATE ON reserve_events
BEGIN
    SELECT RAISE(ABORT, 'append a compensating reservation instead');
END;
CREATE TRIGGER reserve_no_delete BEFORE DELETE ON reserve_events
BEGIN
    SELECT RAISE(ABORT, 'append a compensating reservation instead');
END;
CREATE TRIGGER grant_only_revoke BEFORE UPDATE ON grants
WHEN NEW.id <> OLD.id OR NEW.action <> OLD.action OR NEW.goal_id IS NOT OLD.goal_id
  OR NEW.account_id IS NOT OLD.account_id OR NEW.max_per_action_minor IS NOT OLD.max_per_action_minor
  OR NEW.max_per_cycle_minor IS NOT OLD.max_per_cycle_minor OR NEW.granted_at <> OLD.granted_at
  OR OLD.revoked_at IS NOT NULL OR NEW.revoked_at IS NULL
BEGIN
    SELECT RAISE(ABORT, 'revoke and reissue the grant');
END;
CREATE TRIGGER grant_no_delete BEFORE DELETE ON grants
BEGIN
    SELECT RAISE(ABORT, 'revoke instead of replacing a grant');
END;
CREATE TRIGGER operations_no_update BEFORE UPDATE ON operations
BEGIN
    SELECT RAISE(ABORT, 'immutable command');
END;
CREATE TRIGGER operations_no_delete BEFORE DELETE ON operations
BEGIN
    SELECT RAISE(ABORT, 'immutable command');
END;
CREATE TRIGGER change_log_no_update BEFORE UPDATE ON change_log
BEGIN
    SELECT RAISE(ABORT, 'immutable change log');
END;
CREATE TRIGGER change_log_no_delete BEFORE DELETE ON change_log
BEGIN
    SELECT RAISE(ABORT, 'immutable change log');
END;

PRAGMA user_version = 1;
COMMIT;
