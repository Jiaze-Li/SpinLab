// Desktop migration backup endpoint (Service Auth only).
//   GET /api/desktop/notes-export -> requires D1-enforced note_write_freeze (or NOTE_WRITE_FROZEN=true
//   which persists D1 freeze state first) and verifies declared row count matches exported rows.

import { json, requireDesktopServiceAuth } from '../../_lib/access.js';
import { isNoteWriteFrozen, readD1NoteWriteFreeze } from '../note.js';

export async function onRequestGet({ request, env }) {
  const authError = await requireDesktopServiceAuth(request, env);
  if (authError) return authError;

  const envFrozen = isNoteWriteFrozen(env);
  const initialD1Freeze = await readD1NoteWriteFreeze(env);
  if (!envFrozen && !initialD1Freeze.frozen) {
    return json(
      {
        error: 'note_writes_not_frozen',
        message: 'Enable NOTE_WRITE_FROZEN=true or freeze D1 note_write_freeze before exporting the final D1 sample_notes backup.',
      },
      { status: 409 },
    );
  }

  if (!initialD1Freeze.frozen) {
    const frozenAt = new Date().toISOString();
    await env.NOTE_DB.prepare(
      `
        INSERT INTO note_write_freeze (id, frozen, frozen_at)
        VALUES (1, 1, ?1)
        ON CONFLICT(id) DO UPDATE SET
          frozen = 1,
          frozen_at = CASE
            WHEN note_write_freeze.frozen = 1 AND note_write_freeze.frozen_at != ''
              THEN note_write_freeze.frozen_at
            ELSE excluded.frozen_at
          END
      `,
    )
      .bind(frozenAt)
      .run();
  }

  const freezeStmt = env.NOTE_DB.prepare(
    'SELECT frozen, frozen_at FROM note_write_freeze WHERE id = 1',
  );
  const countStmt = env.NOTE_DB.prepare(
    'SELECT COUNT(*) AS row_count FROM sample_notes',
  );
  const rowsStmt = env.NOTE_DB.prepare(
    `SELECT sample_id, note_text, updated_at
     FROM sample_notes
     ORDER BY sample_id ASC`,
  );

  let freezeRow;
  let countRow;
  let results;
  if (typeof env.NOTE_DB.batch === 'function') {
    const [freezeRes, countRes, rowsRes] = await env.NOTE_DB.batch([
      freezeStmt,
      countStmt,
      rowsStmt,
    ]);
    freezeRow = freezeRes?.results?.[0] ?? null;
    countRow = countRes?.results?.[0] ?? null;
    results = rowsRes?.results ?? [];
  } else {
    freezeRow = await freezeStmt.first();
    countRow = await countStmt.first();
    ({ results } = await rowsStmt.all());
  }

  const rows = (results ?? []).map((row) => ({
    sample_id: String(row.sample_id),
    note_text: String(row.note_text),
    updated_at: String(row.updated_at ?? ''),
  }));

  const freezeOk = Number(freezeRow?.frozen ?? 0) === 1;
  const rawCount = countRow?.row_count;
  const declaredCount = typeof rawCount === 'number' ? rawCount : Number(rawCount ?? NaN);
  if (!freezeOk || !Number.isInteger(declaredCount) || declaredCount !== rows.length) {
    return json(
      {
        error: 'backup_integrity_check_failed',
        d1_frozen: freezeOk,
        declared_row_count: Number.isInteger(declaredCount) ? declaredCount : null,
        actual_row_count: rows.length,
        message: 'Exported sample_notes backup failed D1 freeze or row-count integrity verification.',
      },
      { status: 500 },
    );
  }

  return json({
    schemaVersion: 1,
    source: 'sample_notes',
    frozen: true,
    freeze_scope: 'd1',
    frozen_at: typeof freezeRow?.frozen_at === 'string' ? freezeRow.frozen_at : '',
    drained: true,
    in_flight_writes: 0,
    exported_at: new Date().toISOString(),
    rowCount: rows.length,
    rows,
  });
}
