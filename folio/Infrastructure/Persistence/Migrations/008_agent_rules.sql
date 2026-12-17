-- Previous statements did not distinguish counterparties from item labels.
-- Preserve them for reconciliation without guessing a rule's merchant.
ALTER TABLE source_events ADD COLUMN identified_merchant INTEGER NOT NULL DEFAULT 0
    CHECK (identified_merchant IN (0,1));
CREATE TRIGGER retain_merchant_identity BEFORE UPDATE OF identified_merchant ON source_events
WHEN NEW.identified_merchant<>OLD.identified_merchant
BEGIN
    SELECT RAISE(ABORT,'immutable merchant identity');
END;

-- Permanent ledger facts only. The current device binding is checked by the
-- native writer. A version found in a backup cannot authorize this device.
CREATE TABLE agent_rule_versions (
    grant_id TEXT PRIMARY KEY REFERENCES grants(id),
    rule_id TEXT NOT NULL CHECK (length(trim(rule_id))>0),
    revision INTEGER NOT NULL CHECK (revision>0),
    binding TEXT NOT NULL CHECK (length(trim(binding))>0),
    account_id TEXT NOT NULL REFERENCES accounts(id),
    provider TEXT NOT NULL CHECK (provider IN ('alipay','wechat','unionPay','bank')),
    scope TEXT NOT NULL CHECK (length(trim(scope))>0),
    merchant TEXT NOT NULL CHECK (length(trim(merchant))>0),
    category_id TEXT NOT NULL REFERENCES categories(id),
    zone TEXT NOT NULL CHECK (zone='+08:00'),
    expires_at INTEGER NOT NULL CHECK (expires_at BETWEEN 1 AND 253402300799),
    UNIQUE (rule_id,revision),
    UNIQUE (account_id,provider,scope,merchant,revision)
) STRICT;

-- Manual confirmations in 007 keep their original invariants. Each new
-- automatic effect belongs to exactly one immutable rule version.
CREATE TABLE agent_rule_receipts (
    request_id TEXT PRIMARY KEY REFERENCES operations(id),
    grant_id TEXT NOT NULL REFERENCES agent_rule_versions(grant_id),
    transaction_id TEXT NOT NULL REFERENCES transactions(id),
    source_id TEXT NOT NULL UNIQUE REFERENCES source_events(id),
    posting_id TEXT NOT NULL UNIQUE REFERENCES postings(id),
    category_id TEXT NOT NULL REFERENCES categories(id),
    cycle_start TEXT NOT NULL CHECK (date(cycle_start,'start of month') IS cycle_start),
    amount_minor INTEGER NOT NULL CHECK (amount_minor>0),
    source_snapshot BLOB NOT NULL CHECK (length(source_snapshot)=32)
) STRICT;
CREATE INDEX agent_rule_quota ON agent_rule_receipts(grant_id,cycle_start);

-- Both unique constraints and the immediate predecessor must agree. This
-- prevents a renamed rule from resetting the allowance for an existing scope.
CREATE VIEW v_agent_rule_lineage AS
SELECT v.grant_id, hex(v.rule_id)||':'||v.revision||':'||hex(v.binding)||':'||hex(v.account_id)
    ||':'||v.provider||':'||hex(v.scope)||':'||hex(v.merchant)||':'||hex(v.category_id)
    ||':'||v.zone||':'||v.expires_at||':'||g.granted_at||':'||g.max_per_action_minor
    ||':'||g.max_per_cycle_minor AS proof
FROM agent_rule_versions v JOIN grants g ON g.id=v.grant_id
JOIN operations o ON o.id=g.id JOIN categories c ON c.id=v.category_id
WHERE g.action='classify' AND g.account_id=v.account_id AND g.granted_at<v.expires_at
  AND g.max_per_action_minor>0 AND g.max_per_cycle_minor>=g.max_per_action_minor
  AND c.kind='expense' AND o.actor='user' AND o.action='plan' AND o.grant_id IS NULL
  AND o.created_at=g.granted_at
  AND (v.revision=1 OR EXISTS (
    SELECT 1 FROM agent_rule_versions p JOIN grants prior ON prior.id=p.grant_id
    WHERE p.rule_id=v.rule_id AND p.revision=v.revision-1 AND prior.revoked_at<=g.granted_at
      AND p.account_id=v.account_id AND p.provider=v.provider AND p.scope=v.scope
      AND p.merchant=v.merchant AND p.zone=v.zone
  ));

CREATE TRIGGER agent_rule_guard AFTER INSERT ON agent_rule_versions
BEGIN
    SELECT RAISE(ABORT,'invalid classification grant') WHERE NOT EXISTS (
        SELECT 1 FROM v_agent_rule_lineage v JOIN grants g ON g.id=v.grant_id
        JOIN accounts a ON a.id=NEW.account_id JOIN categories c ON c.id=NEW.category_id
        WHERE v.grant_id=NEW.grant_id AND g.revoked_at IS NULL
          AND a.archived_at IS NULL AND a.known_from IS NOT NULL
          AND (a.is_spendable=1 OR a.kind IN ('credit_card','pay_later'))
          AND c.archived_at IS NULL AND (c.parent_id IS NULL OR EXISTS (
              SELECT 1 FROM categories parent WHERE parent.id=c.parent_id
                AND parent.kind='expense' AND parent.parent_id IS NULL AND parent.archived_at IS NULL))
    );
    INSERT INTO change_log(operation_id,entity,entity_id,field,new_value)
    SELECT grant_id,'agent_rule_versions',grant_id,'proof',proof FROM v_agent_rule_lineage
    WHERE grant_id=NEW.grant_id;
END;

CREATE TRIGGER agent_rule_revoke_guard BEFORE UPDATE OF revoked_at ON grants
WHEN EXISTS (
    SELECT 1 FROM agent_rule_receipts r JOIN operations o ON o.id=r.request_id
    WHERE r.grant_id=OLD.id AND o.created_at>NEW.revoked_at
)
BEGIN SELECT RAISE(ABORT,'revocation predates classification'); END;

-- Check the live old annotation before it is overwritten. An explicit undo
-- can restore an earlier, already receipted annotation via the same UPSERT.
CREATE TRIGGER agent_rule_preserve_insert BEFORE INSERT ON posting_details
WHEN EXISTS (SELECT 1 FROM posting_details d WHERE d.posting_id=NEW.posting_id
             AND (d.category_id IS NOT NULL OR d.manually_locked=1 OR d.project_id IS NOT NEW.project_id))
 AND EXISTS (SELECT 1 FROM operations o WHERE o.id=NEW.operation_id AND o.actor='agent' AND o.action='classify')
 AND NOT EXISTS (SELECT 1 FROM agent_rule_receipts r WHERE r.request_id=NEW.operation_id
                 AND r.posting_id=NEW.posting_id AND r.category_id=NEW.category_id)
BEGIN SELECT RAISE(ABORT,'protected classification'); END;
CREATE TRIGGER agent_rule_preserve_update BEFORE UPDATE ON posting_details
WHEN (OLD.category_id IS NOT NULL OR OLD.manually_locked=1 OR OLD.project_id IS NOT NEW.project_id)
 AND EXISTS (SELECT 1 FROM operations o WHERE o.id=NEW.operation_id AND o.actor='agent' AND o.action='classify')
 AND NOT EXISTS (SELECT 1 FROM agent_rule_receipts r WHERE r.request_id=NEW.operation_id
                 AND r.posting_id=NEW.posting_id AND r.category_id=NEW.category_id)
BEGIN SELECT RAISE(ABORT,'protected classification'); END;

-- Keep historical evidence valid across an explicit unlink, correction,
-- reversal or re-import. Only a live link still owns the current event fields.
CREATE VIEW v_agent_rule_provenance AS
SELECT r.request_id
FROM agent_rule_receipts r JOIN agent_rule_versions v ON v.grant_id=r.grant_id
JOIN v_agent_rule_lineage valid ON valid.grant_id=v.grant_id
JOIN change_log h ON h.operation_id=v.grant_id AND h.entity_id=v.grant_id
    AND h.entity='agent_rule_versions' AND h.field='proof' AND h.new_value=valid.proof
JOIN grants g ON g.id=r.grant_id JOIN operations o ON o.id=r.request_id
JOIN transactions t ON t.id=r.transaction_id JOIN operations own ON own.id=t.operation_id
JOIN postings p ON p.id=r.posting_id JOIN accounts expense ON expense.id=p.account_id
JOIN source_events s ON s.id=r.source_id
JOIN source_links l ON l.transaction_id=t.id AND l.event_id=s.id AND l.created_entry=1
JOIN import_batches b ON b.id=l.import_id JOIN operations i ON i.id=b.operation_id
JOIN batch_events e ON e.batch_id=b.id AND e.event_id=s.id
WHERE o.actor='agent' AND o.action='classify' AND o.grant_id=v.grant_id
  AND o.created_at<v.expires_at AND (g.revoked_at IS NULL OR o.created_at<=g.revoked_at)
  AND r.cycle_start=date(o.created_at,'unixepoch',v.zone,'start of month')
  AND r.category_id=v.category_id AND r.amount_minor<=g.max_per_action_minor
  AND t.kind='expense' AND t.status='posted' AND t.id=t.operation_id AND t.operation_id=l.operation_id
  AND own.actor='user' AND own.action='record' AND own.grant_id IS NULL
  AND p.transaction_id=t.id AND p.amount_minor=r.amount_minor AND expense.kind='expense'
  AND EXISTS (SELECT 1 FROM postings paid WHERE paid.transaction_id=t.id
              AND paid.account_id=v.account_id AND paid.amount_minor=-r.amount_minor)
  AND b.provider=v.provider AND b.payload_hash IS NOT NULL AND e.disposition='added'
  AND i.actor='user' AND i.action='import' AND i.grant_id IS NULL
  AND i.created_at>g.granted_at AND i.created_at<=o.created_at AND i.created_at=s.received_at
  AND NOT EXISTS (SELECT 1 FROM batch_events prior WHERE prior.event_id=e.event_id
                  AND prior.rowid<e.rowid AND prior.disposition IN ('added','matched','conflict'))
  AND s.provider=v.provider AND s.source_scope=v.scope AND s.merchant_hint=v.merchant AND s.identified_merchant=1
  AND s.event_type IN ('payment','debit') AND s.direction='out' AND s.amount_minor=r.amount_minor
  AND s.external_id IS NOT NULL AND s.revision_of IS NULL AND s.conflicts_with IS NULL AND s.date_only=0
  AND s.occurred_at=t.occurred_at AND s.occurred_at>g.granted_at AND s.occurred_at<=o.created_at
  AND (l.unlinked_by IS NOT NULL OR (s.account_id=v.account_id AND s.import_id=b.id
       AND s.state='accepted' AND s.review_reason IS NULL AND b.undone_by IS NULL));

-- Recheck the five before/after values when reading a backup or undoing.
-- The old detail row may carry a project, but no classification or manual lock.
CREATE VIEW v_agent_rule_audit AS
SELECT r.request_id, project.new_value AS project_id,
    hex(r.grant_id)||':'||hex(r.transaction_id)||':'||hex(r.source_id)||':'||hex(r.posting_id)
    ||':'||hex(r.category_id)||':'||r.cycle_start||':'||r.amount_minor||':'||hex(r.source_snapshot)
    ||':'||o.created_at||':'||hex(s.external_id)||':'||s.occurred_at||':'||s.received_at
    ||':'||hex(l.id)||':'||hex(l.import_id)||':'||ex.old_value||':'||hex(op.old_value)||':'||quote(project.old_value) AS proof
FROM agent_rule_receipts r JOIN operations o ON o.id=r.request_id
JOIN source_events s ON s.id=r.source_id
JOIN source_links l ON l.event_id=s.id AND l.transaction_id=r.transaction_id AND l.created_entry=1
JOIN change_log ex ON ex.operation_id=r.request_id AND ex.entity='posting_details'
    AND ex.entity_id=r.posting_id AND ex.field='existed'
JOIN change_log cat ON cat.operation_id=r.request_id AND cat.entity=ex.entity
    AND cat.entity_id=r.posting_id AND cat.field='category_id'
JOIN change_log op ON op.operation_id=r.request_id AND op.entity=ex.entity
    AND op.entity_id=r.posting_id AND op.field='operation_id'
JOIN change_log project ON project.operation_id=r.request_id AND project.entity=ex.entity
    AND project.entity_id=r.posting_id AND project.field='project_id'
JOIN change_log lock ON lock.operation_id=r.request_id AND lock.entity=ex.entity
    AND lock.entity_id=r.posting_id AND lock.field='manually_locked'
WHERE ex.new_value='1' AND cat.old_value IS NULL AND cat.new_value=r.category_id
  AND op.new_value=r.request_id AND project.old_value IS project.new_value AND lock.new_value='0'
  AND ((ex.old_value='0' AND lock.old_value IS NULL AND op.old_value IS NULL AND project.old_value IS NULL)
    OR (ex.old_value='1' AND lock.old_value='0' AND op.old_value<>r.request_id
        AND EXISTS (SELECT 1 FROM operations prior WHERE prior.id=op.old_value)));

CREATE TRIGGER agent_rule_receipt_guard AFTER INSERT ON agent_rule_receipts
BEGIN
    SELECT RAISE(ABORT,'invalid automatic classification') WHERE NOT EXISTS (
        SELECT 1 FROM v_agent_rule_provenance p JOIN v_agent_rule_audit h ON h.request_id=p.request_id
        JOIN agent_rule_versions v ON v.grant_id=NEW.grant_id JOIN grants g ON g.id=v.grant_id
        JOIN transactions t ON t.id=NEW.transaction_id JOIN accounts a ON a.id=v.account_id
        JOIN source_links l ON l.transaction_id=t.id AND l.event_id=NEW.source_id AND l.created_entry=1
        JOIN posting_details d ON d.posting_id=NEW.posting_id JOIN categories c ON c.id=v.category_id
        WHERE p.request_id=NEW.request_id AND g.revoked_at IS NULL AND l.unlinked_by IS NULL
          AND t.business_day>=a.known_from AND a.archived_at IS NULL
          AND (a.is_spendable=1 OR a.kind IN ('credit_card','pay_later'))
          AND d.operation_id=NEW.request_id AND d.category_id=c.id AND d.manually_locked=0
          AND d.project_id IS h.project_id AND c.archived_at IS NULL
          AND (c.parent_id IS NULL OR EXISTS (
              SELECT 1 FROM categories parent WHERE parent.id=c.parent_id
                AND parent.kind='expense' AND parent.parent_id IS NULL AND parent.archived_at IS NULL))
          AND NOT EXISTS (SELECT 1 FROM transactions u
                          WHERE u.kind='reversal' AND u.related_id=t.id AND u.status='posted')
    );
    -- Every version shares the same counter. An undo never removes a receipt.
    SELECT RAISE(ABORT,'rule quota or clock rollback') WHERE EXISTS (
        SELECT 1 FROM agent_rule_versions v JOIN grants g ON g.id=v.grant_id
        JOIN operations o ON o.id=NEW.request_id
        WHERE v.grant_id=NEW.grant_id AND (
            NEW.amount_minor>g.max_per_cycle_minor-(
                SELECT coalesce(sum(r.amount_minor),0) FROM agent_rule_receipts r
                JOIN agent_rule_versions other ON other.grant_id=r.grant_id
                WHERE other.rule_id=v.rule_id AND r.cycle_start=NEW.cycle_start AND r.request_id<>NEW.request_id)
            OR EXISTS (SELECT 1 FROM agent_rule_receipts r
                       JOIN operations previous ON previous.id=r.request_id
                       WHERE r.grant_id=v.grant_id AND previous.created_at>o.created_at))
    );
    INSERT INTO change_log(operation_id,entity,entity_id,field,new_value)
    SELECT request_id,'agent_rule_receipts',request_id,'proof',proof FROM v_agent_rule_audit
    WHERE request_id=NEW.request_id;
END;

CREATE TRIGGER agent_rule_no_update BEFORE UPDATE ON agent_rule_versions
BEGIN SELECT RAISE(ABORT,'revoke and reissue'); END;
CREATE TRIGGER agent_rule_no_delete BEFORE DELETE ON agent_rule_versions
BEGIN SELECT RAISE(ABORT,'retain rule history'); END;
CREATE TRIGGER agent_rule_receipt_no_update BEFORE UPDATE ON agent_rule_receipts
BEGIN SELECT RAISE(ABORT,'immutable automatic receipt'); END;
CREATE TRIGGER agent_rule_receipt_no_delete BEFORE DELETE ON agent_rule_receipts
BEGIN SELECT RAISE(ABORT,'retain automatic receipt'); END;

PRAGMA user_version = 8;
