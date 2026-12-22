-- Only metadata. Payments, skips and the end of a series remain in cash_commitments.
CREATE TABLE subscriptions (
    series_id TEXT PRIMARY KEY REFERENCES cash_commitments(id),
    operation_id TEXT NOT NULL UNIQUE REFERENCES operations(id),
    auto_renew INTEGER NOT NULL CHECK (auto_renew IN (0,1)),
    reminder_days INTEGER NOT NULL CHECK (reminder_days BETWEEN 0 AND 30),
    stopped_at INTEGER CHECK (stopped_at IS NULL OR stopped_at>=0)
) STRICT;

CREATE TRIGGER subscription_insert_guard BEFORE INSERT ON subscriptions
WHEN NEW.stopped_at IS NOT NULL OR NOT EXISTS (
    SELECT 1 FROM cash_commitments c JOIN operations o ON o.id=NEW.operation_id
    WHERE c.id=NEW.series_id AND c.direction='out' AND c.series_id IS NULL
      AND c.monthly_day IS NOT NULL AND c.stop_before IS NULL AND o.actor='user' AND o.action='plan'
)
BEGIN
    SELECT RAISE(ABORT,'invalid subscription');
END;

CREATE TRIGGER subscription_update_guard BEFORE UPDATE ON subscriptions
WHEN NEW.series_id<>OLD.series_id OR NEW.operation_id=OLD.operation_id
  OR (NEW.stopped_at IS NOT NULL AND OLD.stopped_at IS NOT NULL) OR NOT EXISTS (
    SELECT 1 FROM cash_commitments c JOIN operations o ON o.id=NEW.operation_id
    WHERE c.id=NEW.series_id AND c.direction='out' AND c.series_id IS NULL
      AND c.monthly_day IS NOT NULL AND c.stop_before IS NULL AND o.actor='user' AND o.action='plan'
)
BEGIN
    SELECT RAISE(ABORT,'invalid subscription change');
END;

CREATE TRIGGER subscription_retain BEFORE DELETE ON subscriptions
BEGIN
    SELECT RAISE(ABORT,'retain subscription history');
END;

PRAGMA user_version = 16;
