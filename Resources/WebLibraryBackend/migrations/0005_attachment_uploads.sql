-- Additive migration for phone photos (#263). Never modifies or drops existing tables.
-- One row per photo the phone uploaded to the private R2 bucket. The bytes stay in R2 until
-- Desktop acknowledges the matching attachmentAdd operation as applied, rejected or discarded;
-- `released_at` records when the object was deleted. There is no time-based expiry for an
-- upload that has an operation: only uploads that never got an operation are cleaned up, counted
-- from `updated_at` (refreshed when the operation is submitted).
CREATE TABLE IF NOT EXISTS attachment_uploads (
  operation_id TEXT PRIMARY KEY,
  r2_key TEXT NOT NULL,
  sha256 TEXT NOT NULL,
  byte_size INTEGER NOT NULL,
  media_type TEXT NOT NULL,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  released_at TEXT,
  release_reason TEXT
);

CREATE INDEX IF NOT EXISTS idx_attachment_uploads_held
  ON attachment_uploads(released_at, updated_at);
