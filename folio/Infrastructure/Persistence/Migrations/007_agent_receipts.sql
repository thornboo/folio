-- A receipt is an immutable record of a human-confirmed effect. It never grants
-- permission to replay that effect, including after a restore on another device.
CREATE TABLE agent_receipts (
    request_id TEXT PRIMARY KEY REFERENCES operations(id),
    task_id TEXT NOT NULL CHECK (length(trim(task_id))>0),
    group_id TEXT NOT NULL CHECK (length(trim(group_id))>0),
    item_index INTEGER NOT NULL CHECK (item_index>=0 AND item_index<item_count),
    item_count INTEGER NOT NULL CHECK (item_count BETWEEN 1 AND 20),
    digest BLOB NOT NULL CHECK (length(digest)=32),
    source_snapshot BLOB NOT NULL CHECK (length(source_snapshot)=32),
    kind TEXT NOT NULL CHECK (kind IN ('classify','link','refund')),
    transaction_id TEXT NOT NULL REFERENCES transactions(id),
    source_id TEXT REFERENCES source_events(id),
    posting_id TEXT REFERENCES postings(id),
    category_id TEXT REFERENCES categories(id),
    refund_id TEXT UNIQUE REFERENCES transactions(id),
    amount_minor INTEGER NOT NULL CHECK (amount_minor>0),
    UNIQUE(group_id,item_index),
    UNIQUE(group_id,posting_id),
    CHECK ((kind='classify' AND source_id IS NULL AND posting_id IS NOT NULL
            AND category_id IS NOT NULL AND refund_id IS NULL)
        OR (kind IN ('link','refund') AND item_count=1 AND source_id IS NOT NULL
            AND posting_id IS NULL AND category_id IS NULL AND (kind='refund')=(refund_id IS NOT NULL)))
) STRICT;
CREATE INDEX agent_by_task ON agent_receipts(task_id);
CREATE INDEX agent_by_expense ON agent_receipts(transaction_id);

-- These facts survive subsequent edits and reversals. A closed evidence link
-- can refer to an event later adopted by a different import or account.
CREATE VIEW v_agent_receipt_provenance AS
SELECT r.request_id
FROM agent_receipts r JOIN operations o ON o.id=r.request_id
JOIN transactions t ON t.id=r.transaction_id
WHERE o.actor='user' AND o.grant_id IS NULL
  AND o.action=CASE r.kind WHEN 'classify' THEN 'classify' ELSE 'match' END
  AND t.kind='expense' AND t.status='posted'
  AND CASE r.kind WHEN 'classify' THEN EXISTS (
    SELECT 1 FROM postings p JOIN accounts a ON a.id=p.account_id
    JOIN categories c ON c.id=r.category_id
    JOIN change_log d ON d.operation_id=r.request_id AND d.entity='posting_details'
        AND d.entity_id=p.id AND d.field='category_id' AND d.new_value=c.id
    WHERE p.id=r.posting_id AND p.transaction_id=t.id AND p.amount_minor=r.amount_minor
      AND a.kind='expense' AND c.kind='expense'
  ) ELSE EXISTS (
    SELECT 1 FROM source_events s JOIN source_links l ON l.event_id=s.id
    JOIN change_log d ON d.operation_id=r.request_id AND d.entity='source_events'
        AND d.entity_id=s.id AND d.field='decision' AND d.new_value IS NOT NULL
    JOIN postings paid ON paid.transaction_id=t.id AND paid.amount_minor<0
    JOIN accounts a ON a.id=paid.account_id
    WHERE s.id=r.source_id AND s.amount_minor=r.amount_minor AND s.external_id IS NOT NULL
      AND l.import_id IS NOT NULL AND (l.unlinked_by IS NOT NULL OR s.account_id=paid.account_id)
      AND ((r.kind='link' AND s.event_type IN ('payment','debit') AND s.direction='out'
            AND l.transaction_id=t.id AND l.created_entry=0
            AND l.operation_id=r.request_id AND paid.amount_minor=-r.amount_minor)
        OR (r.kind='refund' AND s.event_type='refund' AND s.direction='in'
            AND l.transaction_id=r.refund_id AND l.created_entry=1
            AND a.is_spendable=1 AND a.known_from IS NOT NULL AND paid.amount_minor<=-r.amount_minor
            AND EXISTS (
                SELECT 1 FROM transactions f JOIN operations own ON own.id=f.operation_id
                JOIN postings p ON p.transaction_id=f.id AND p.account_id=paid.account_id
                WHERE f.id=r.refund_id AND f.kind='refund' AND f.status='posted' AND f.related_id=t.id
                  AND p.amount_minor=r.amount_minor AND f.operation_id=l.operation_id
                  AND own.actor='user' AND own.action='record' AND own.grant_id IS NULL
            )))
  ) END;

-- Keep a second representation of confirmation metadata and undo values in
-- the operation log. Backups compare the two after checking the exact schema.
CREATE VIEW v_agent_receipt_audit AS
SELECT r.request_id, hex(r.task_id)||':'||hex(r.group_id)||':'||r.item_index||':'||r.item_count
    ||':'||hex(r.digest)||':'||hex(r.source_snapshot)||':'||r.kind||':'||hex(r.transaction_id)
    ||':'||hex(r.source_id)||':'||hex(r.posting_id)||':'||hex(r.category_id)||':'||hex(r.refund_id)
    ||':'||r.amount_minor||':'||(
        SELECT group_concat(value,':') FROM (
            SELECT field||'='||quote(old_value)||'>'||quote(new_value) AS value FROM change_log
            WHERE operation_id=r.request_id AND (
                (entity='posting_details' AND entity_id=r.posting_id
                    AND field IN ('existed','operation_id','category_id','project_id','manually_locked'))
                OR (entity='source_events' AND entity_id=r.source_id AND field='decision'))
            ORDER BY field
        )
    ) AS proof
FROM agent_receipts r;

CREATE TRIGGER agent_receipt_guard AFTER INSERT ON agent_receipts
BEGIN
    SELECT RAISE(ABORT,'inconsistent confirmation group') WHERE EXISTS (
        SELECT 1 FROM agent_receipts r WHERE r.group_id=NEW.group_id
          AND (r.task_id<>NEW.task_id OR r.digest<>NEW.digest OR r.item_count<>NEW.item_count)
    );
    SELECT RAISE(ABORT,'invalid receipt provenance') WHERE NOT EXISTS (
        SELECT 1 FROM v_agent_receipt_provenance WHERE request_id=NEW.request_id
    ) OR EXISTS (
        SELECT 1 FROM transactions WHERE kind='reversal' AND status='posted'
          AND (related_id=NEW.transaction_id OR related_id=NEW.refund_id)
    );
    SELECT RAISE(ABORT,'invalid category confirmation') WHERE NEW.kind='classify' AND NOT EXISTS (
        SELECT 1 FROM posting_details d JOIN categories c ON c.id=d.category_id
        WHERE d.posting_id=NEW.posting_id AND d.operation_id=NEW.request_id
          AND d.manually_locked=1 AND d.category_id=NEW.category_id AND c.archived_at IS NULL
          AND (c.parent_id IS NULL OR EXISTS (
              SELECT 1 FROM categories parent WHERE parent.id=c.parent_id
                AND parent.kind='expense' AND parent.parent_id IS NULL AND parent.archived_at IS NULL))
          AND 5=(
              SELECT count(*) FROM change_log h WHERE h.operation_id=NEW.request_id
                AND h.entity='posting_details' AND h.entity_id=d.posting_id AND (
                    (h.field='existed' AND h.old_value IN ('0','1') AND h.new_value='1')
                    OR (h.field='operation_id' AND h.new_value=d.operation_id)
                    OR (h.field='category_id' AND h.new_value=d.category_id)
                    OR (h.field='manually_locked' AND h.old_value IS NOT '1' AND h.new_value='1')
                    OR (h.field='project_id' AND h.old_value IS d.project_id AND h.new_value IS d.project_id))
          )
    );
    SELECT RAISE(ABORT,'invalid source confirmation') WHERE NEW.kind<>'classify' AND NOT EXISTS (
        SELECT 1 FROM source_links l JOIN source_events s ON s.id=l.event_id
        JOIN accounts a ON a.id=s.account_id
        WHERE s.id=NEW.source_id AND s.state='accepted' AND l.unlinked_by IS NULL
          AND s.import_id=l.import_id AND a.archived_at IS NULL
          AND l.transaction_id=coalesce(NEW.refund_id,NEW.transaction_id)
          AND l.operation_id=coalesce(NEW.refund_id,NEW.request_id)
    );
    INSERT INTO change_log(operation_id,entity,entity_id,field,new_value)
    SELECT request_id,'agent_receipts',request_id,'proof',proof
    FROM v_agent_receipt_audit WHERE request_id=NEW.request_id;
END;

CREATE TRIGGER agent_receipt_no_update BEFORE UPDATE ON agent_receipts
BEGIN
    SELECT RAISE(ABORT,'receipt is immutable');
END;
CREATE TRIGGER agent_receipt_no_delete BEFORE DELETE ON agent_receipts
BEGIN
    SELECT RAISE(ABORT,'receipt is immutable');
END;

PRAGMA user_version = 7;
