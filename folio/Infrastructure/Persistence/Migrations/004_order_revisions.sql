-- The original conflicts_with field permanently forbids acceptance. Keep its legacy
-- meaning and preserve the same provenance for reviewable, imported revisions.
ALTER TABLE source_events ADD COLUMN revision_of TEXT REFERENCES source_events(id) CHECK (revision_of <> id);
DROP INDEX source_identity;
CREATE UNIQUE INDEX source_identity ON source_events(provider, source_scope, event_type, external_id)
    WHERE external_id IS NOT NULL AND conflicts_with IS NULL AND (import_id IS NULL OR state='accepted');
CREATE UNIQUE INDEX one_accepted_order ON source_events(provider, source_scope, external_id, (event_type='refund'))
    WHERE import_id IS NOT NULL AND external_id IS NOT NULL AND state='accepted';

DROP TRIGGER protect_source;
UPDATE source_events
SET revision_of=conflicts_with, conflicts_with=NULL,
    state=CASE WHEN state='conflict' THEN 'pending' ELSE state END
WHERE import_id IS NOT NULL AND conflicts_with IS NOT NULL;

CREATE TRIGGER protect_source BEFORE UPDATE ON source_events
WHEN OLD.provider <> NEW.provider OR OLD.source_scope <> NEW.source_scope
    OR OLD.external_id IS NOT NEW.external_id OR OLD.event_type <> NEW.event_type
    OR OLD.conflicts_with IS NOT NEW.conflicts_with OR OLD.revision_of IS NOT NEW.revision_of
    OR (OLD.amount_minor IS NOT NULL AND OLD.amount_minor IS NOT NEW.amount_minor)
    OR (OLD.direction IS NOT NULL AND OLD.direction IS NOT NEW.direction)
    OR (NEW.state <> 'accepted' AND EXISTS (
        SELECT 1 FROM source_links WHERE event_id = OLD.id AND unlinked_by IS NULL
    ))
BEGIN
    SELECT RAISE(ABORT, 'retain conflicting evidence separately');
END;
PRAGMA user_version = 4;
