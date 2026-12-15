-- Preserve legacy evidence. Only events explicitly adopted by the importer appear in its inbox.
ALTER TABLE import_batches ADD COLUMN payload_hash TEXT;
ALTER TABLE import_batches ADD COLUMN duplicate_count INTEGER NOT NULL DEFAULT 0 CHECK (duplicate_count >= 0);
ALTER TABLE import_batches ADD COLUMN skipped_count INTEGER NOT NULL DEFAULT 0 CHECK (skipped_count >= 0);
ALTER TABLE import_batches ADD COLUMN retained_count INTEGER NOT NULL DEFAULT 0 CHECK (retained_count >= 0);

ALTER TABLE source_events ADD COLUMN import_id TEXT REFERENCES import_batches(id);
ALTER TABLE source_events ADD COLUMN method_hint TEXT;
ALTER TABLE source_events ADD COLUMN category_hint TEXT;
ALTER TABLE source_events ADD COLUMN review_reason TEXT;
ALTER TABLE source_events ADD COLUMN date_only INTEGER NOT NULL DEFAULT 0 CHECK (date_only IN (0,1));
CREATE INDEX events_by_import ON source_events(import_id, state) WHERE import_id IS NOT NULL;

-- A matching bank debit must not claim ownership of an existing wallet purchase.
ALTER TABLE source_links ADD COLUMN import_id TEXT REFERENCES import_batches(id);
ALTER TABLE source_links ADD COLUMN created_entry INTEGER NOT NULL DEFAULT 0
    CHECK (created_entry IN (0,1) AND (created_entry=0 OR import_id IS NOT NULL));
CREATE INDEX links_by_import ON source_links(import_id, transaction_id) WHERE unlinked_by IS NULL;
CREATE UNIQUE INDEX one_import_owner ON source_links(transaction_id) WHERE created_entry=1;

CREATE TRIGGER check_import_link BEFORE INSERT ON source_links
WHEN NEW.import_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM source_events e JOIN import_batches b ON b.id=e.import_id
    JOIN transactions t ON t.id=NEW.transaction_id
    WHERE e.id=NEW.event_id AND b.id=NEW.import_id AND b.undone_by IS NULL
       AND NOT EXISTS (SELECT 1 FROM transactions r WHERE r.related_id=t.id AND r.kind='reversal' AND r.status='posted')
       AND (NEW.created_entry=0 OR t.operation_id=NEW.operation_id)
)
BEGIN
    SELECT RAISE(ABORT, 'invalid import provenance');
END;
CREATE TRIGGER preserve_import_link BEFORE UPDATE ON source_links
WHEN NEW.import_id IS NOT OLD.import_id OR NEW.created_entry <> OLD.created_entry
BEGIN
    SELECT RAISE(ABORT, 'cannot change import ownership');
END;

PRAGMA user_version = 3;
