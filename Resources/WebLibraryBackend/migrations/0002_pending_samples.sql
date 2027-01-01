CREATE TABLE IF NOT EXISTS pending_samples (
  submission_id TEXT PRIMARY KEY,
  payload TEXT NOT NULL,
  created_at TEXT NOT NULL,
  received_at TEXT
);
