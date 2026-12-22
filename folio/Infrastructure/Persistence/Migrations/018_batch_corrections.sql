-- An edit owns one immutable receipt and one before/after image per affected expense.
-- Financial replacements use normal posted journals. Undo is a separate operation.
CREATE TABLE batch_corrections (
    id TEXT PRIMARY KEY REFERENCES operations(id),
    item_count INTEGER NOT NULL CHECK (item_count>0),
    summary TEXT NOT NULL CHECK (length(trim(summary))>0)
) STRICT;

CREATE TABLE batch_correction_items (
    batch_id TEXT NOT NULL REFERENCES batch_corrections(id),
    entry_id TEXT NOT NULL REFERENCES transactions(id),
    result_id TEXT NOT NULL REFERENCES transactions(id),
    before_state TEXT NOT NULL,
    after_state TEXT NOT NULL,
    PRIMARY KEY (batch_id,entry_id),
    UNIQUE (batch_id,result_id)
) STRICT;
CREATE INDEX corrections_by_entry ON batch_correction_items(entry_id);
CREATE INDEX corrections_by_result ON batch_correction_items(result_id);

CREATE TRIGGER batch_correction_guard BEFORE INSERT ON batch_corrections
WHEN NOT EXISTS (
    SELECT 1 FROM operations o JOIN change_log h ON h.operation_id=o.id
    WHERE o.id=NEW.id AND o.actor='user' AND o.action='edit' AND o.grant_id IS NULL
      AND h.entity='planning' AND h.entity_id=o.id AND h.field='batchCorrection'
)
BEGIN SELECT RAISE(ABORT,'batch correction requires a confirmed edit'); END;

CREATE TRIGGER correction_item_guard BEFORE INSERT ON batch_correction_items
WHEN NOT EXISTS (
    SELECT 1 FROM transactions t JOIN transactions r ON r.id=NEW.result_id
    WHERE t.id=NEW.entry_id AND t.kind='expense' AND r.kind='expense'
      AND t.status='posted' AND r.status='posted' AND r.business_day=t.business_day
      AND r.occurred_at=t.occurred_at AND r.memo IS t.memo AND r.channel IS t.channel
      AND NOT EXISTS (SELECT 1 FROM operations u WHERE u.undo_of IN (NEW.batch_id,r.id))
      AND (t.id=r.id OR EXISTS (SELECT 1 FROM operations u WHERE u.undo_of=t.id))
)
BEGIN SELECT RAISE(ABORT,'invalid corrected expense'); END;

CREATE TRIGGER batch_correction_immutable BEFORE UPDATE ON batch_corrections
BEGIN SELECT RAISE(ABORT,'undo the batch instead'); END;
CREATE TRIGGER batch_correction_retain BEFORE DELETE ON batch_corrections
BEGIN SELECT RAISE(ABORT,'retain batch receipt'); END;
CREATE TRIGGER correction_item_immutable BEFORE UPDATE ON batch_correction_items
BEGIN SELECT RAISE(ABORT,'undo the batch instead'); END;
CREATE TRIGGER correction_item_retain BEFORE DELETE ON batch_correction_items
BEGIN SELECT RAISE(ABORT,'retain correction history'); END;

-- Each entry owns its own optional override. NULL restores normal merchant resolution.
CREATE INDEX merchant_edit_history ON change_log(entity_id) WHERE entity='batch_merchants';
CREATE VIEW v_batch_merchants AS
SELECT entry_id, merchant FROM (
    SELECT h.entity_id AS entry_id, h.new_value AS merchant,
           row_number() OVER (PARTITION BY h.entity_id ORDER BY o.rowid DESC) AS position
    FROM change_log h JOIN operations o ON o.id=h.operation_id
    WHERE h.entity='batch_merchants' AND h.field='merchant' AND o.actor='user'
) WHERE position=1 AND merchant IS NOT NULL;

PRAGMA user_version = 18;
