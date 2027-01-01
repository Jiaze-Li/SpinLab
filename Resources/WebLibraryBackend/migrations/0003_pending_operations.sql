-- Additive migration for SpinLab Mobile unified write-back operations (Phase 1).
-- Never modifies or drops sample_notes or pending_samples.
CREATE TABLE IF NOT EXISTS pending_operations (
  operation_id TEXT PRIMARY KEY,
  kind TEXT NOT NULL,
  schema_version INTEGER NOT NULL,
  target_library_id TEXT NOT NULL,
  payload_json TEXT NOT NULL,
  operation_hash TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'accepted',
  receipt_json TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  acked_at TEXT,
  compacted_at TEXT
);

CREATE INDEX IF NOT EXISTS idx_pending_ops_status
  ON pending_operations(status, created_at);
