CREATE TABLE IF NOT EXISTS note_write_freeze (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  frozen INTEGER NOT NULL DEFAULT 0 CHECK (frozen IN (0, 1)),
  frozen_at TEXT NOT NULL DEFAULT ''
);

INSERT OR IGNORE INTO note_write_freeze (id, frozen, frozen_at)
VALUES (1, 0, '');

CREATE TRIGGER IF NOT EXISTS trg_sample_notes_freeze_insert
BEFORE INSERT ON sample_notes
WHEN EXISTS (
  SELECT 1 FROM note_write_freeze WHERE id = 1 AND frozen = 1
)
BEGIN
  SELECT RAISE(ABORT, 'note_writes_frozen');
END;

CREATE TRIGGER IF NOT EXISTS trg_sample_notes_freeze_update
BEFORE UPDATE ON sample_notes
WHEN EXISTS (
  SELECT 1 FROM note_write_freeze WHERE id = 1 AND frozen = 1
)
BEGIN
  SELECT RAISE(ABORT, 'note_writes_frozen');
END;

CREATE TRIGGER IF NOT EXISTS trg_sample_notes_freeze_delete
BEFORE DELETE ON sample_notes
WHEN EXISTS (
  SELECT 1 FROM note_write_freeze WHERE id = 1 AND frozen = 1
)
BEGIN
  SELECT RAISE(ABORT, 'note_writes_frozen');
END;
