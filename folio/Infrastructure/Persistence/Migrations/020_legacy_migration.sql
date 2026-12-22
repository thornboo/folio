-- A bookkeeping export is separate from payment authorizations and bank
-- coverage. It shares the immutable journal, source links and batch undo.
CREATE TABLE legacy_batches (
    id TEXT PRIMARY KEY REFERENCES import_batches(id),
    fingerprint TEXT NOT NULL CHECK (length(fingerprint)=64),
    added INTEGER NOT NULL CHECK (added>=0),
    historical INTEGER NOT NULL CHECK (historical BETWEEN 0 AND added),
    matched INTEGER NOT NULL CHECK (matched>=0),
    expense_minor INTEGER NOT NULL CHECK (expense_minor>=0),
    income_minor INTEGER NOT NULL CHECK (income_minor>=0),
    transfer_minor INTEGER NOT NULL CHECK (transfer_minor>=0),
    cash_before INTEGER NOT NULL,
    cash_after INTEGER NOT NULL,
    CHECK (added+matched>0)
) STRICT;

CREATE TABLE legacy_rows (
    event_id TEXT PRIMARY KEY REFERENCES source_events(id),
    batch_id TEXT NOT NULL REFERENCES legacy_batches(id),
    source_row INTEGER NOT NULL CHECK (source_row>0),
    fingerprint TEXT NOT NULL CHECK (length(fingerprint)=64),
    occurrence INTEGER NOT NULL CHECK (occurrence>=0),
    source_key TEXT CHECK (source_key IS NULL OR length(source_key)=64),
    book TEXT,
    source_account TEXT,
    source_category TEXT,
    source_project TEXT,
    memo TEXT,
    tags TEXT NOT NULL,
    historical INTEGER NOT NULL CHECK (historical IN (0,1)),
    UNIQUE(batch_id,source_row),
    UNIQUE(batch_id,fingerprint,occurrence),
    UNIQUE(batch_id,source_key)
) STRICT;

CREATE TABLE legacy_balances (
    batch_id TEXT NOT NULL REFERENCES legacy_batches(id),
    account_id TEXT NOT NULL REFERENCES accounts(id),
    before_minor INTEGER NOT NULL,
    after_minor INTEGER NOT NULL,
    PRIMARY KEY (batch_id,account_id)
) STRICT;

CREATE TRIGGER legacy_batch_guard BEFORE INSERT ON legacy_batches
WHEN NOT EXISTS (
    SELECT 1 FROM import_batches b JOIN operations o ON o.id=b.operation_id
    WHERE b.id=NEW.id AND b.id=o.id AND b.provider IN ('icost','shark') AND b.payload_hash IS NULL
        AND b.undone_by IS NULL AND o.actor='user' AND o.action='import'
)
BEGIN SELECT RAISE(ABORT,'invalid ledger export batch'); END;

CREATE TRIGGER legacy_row_guard BEFORE INSERT ON legacy_rows
WHEN NOT EXISTS (
    SELECT 1 FROM source_events e JOIN import_batches b ON b.id=e.import_id
    JOIN source_links l ON l.event_id=e.id AND l.import_id=b.id
    JOIN batch_events a ON a.event_id=e.id AND a.batch_id=b.id
    WHERE b.id=NEW.batch_id AND b.provider=e.provider AND b.undone_by IS NULL
        AND e.id=NEW.event_id AND e.state='accepted' AND e.external_id IS NULL
        AND l.unlinked_by IS NULL AND a.disposition=CASE l.created_entry WHEN 1 THEN 'added' ELSE 'matched' END
)
BEGIN SELECT RAISE(ABORT,'invalid ledger export row'); END;

CREATE TRIGGER legacy_batch_immutable BEFORE UPDATE ON legacy_batches
BEGIN SELECT RAISE(ABORT,'immutable migration'); END;
CREATE TRIGGER legacy_batch_retain BEFORE DELETE ON legacy_batches
BEGIN SELECT RAISE(ABORT,'retain migration'); END;
CREATE TRIGGER legacy_row_immutable BEFORE UPDATE ON legacy_rows
BEGIN SELECT RAISE(ABORT,'immutable migration row'); END;
CREATE TRIGGER legacy_row_retain BEFORE DELETE ON legacy_rows
BEGIN SELECT RAISE(ABORT,'retain migration row'); END;
CREATE TRIGGER legacy_balance_immutable BEFORE UPDATE ON legacy_balances
BEGIN SELECT RAISE(ABORT,'immutable migration balance'); END;
CREATE TRIGGER legacy_balance_retain BEFORE DELETE ON legacy_balances
BEGIN SELECT RAISE(ABORT,'retain migration balance'); END;

PRAGMA user_version=20;
