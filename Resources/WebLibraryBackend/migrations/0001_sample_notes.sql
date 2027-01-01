CREATE TABLE IF NOT EXISTS sample_notes (
  sample_id TEXT PRIMARY KEY,
  note_text TEXT NOT NULL DEFAULT '',
  updated_at TEXT NOT NULL
);
