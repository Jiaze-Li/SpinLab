function json(body, init = {}) {
  const headers = new Headers(init.headers);
  headers.set('Content-Type', 'application/json; charset=utf-8');
  return new Response(JSON.stringify(body), {
    ...init,
    headers,
  });
}

function normalizeSampleId(value) {
  if (typeof value !== 'string') {
    return null;
  }
  const text = value.trim();
  return text.length > 0 ? text : null;
}

function normalizeNoteText(value) {
  return typeof value === 'string' ? value : null;
}

async function readNote(env, sampleId) {
  return env.NOTE_DB.prepare(
    'SELECT sample_id, note_text, updated_at FROM sample_notes WHERE sample_id = ?1',
  )
    .bind(sampleId)
    .first();
}

export async function onRequestGet({ request, env }) {
  const url = new URL(request.url);
  const sampleId = normalizeSampleId(url.searchParams.get('sample_id'));
  if (!sampleId) {
    return json({ error: 'Missing sample_id.' }, { status: 400 });
  }

  const row = await readNote(env, sampleId);
  return json({
    sample_id: sampleId,
    note_text: row?.note_text ?? '',
    updated_at: row?.updated_at ?? '',
  });
}

export function isNoteWriteFrozen(env) {
  const flag = String(env?.NOTE_WRITE_FROZEN ?? '').trim().toLowerCase();
  return flag === '1' || flag === 'true';
}

export async function readD1NoteWriteFreeze(env, { allowMissingTable = false } = {}) {
  if (!env?.NOTE_DB) {
    return { frozen: false, frozen_at: '' };
  }
  try {
    const row = await env.NOTE_DB.prepare(
      'SELECT frozen, frozen_at FROM note_write_freeze WHERE id = 1',
    ).first();
    return {
      frozen: Number(row?.frozen ?? 0) === 1,
      frozen_at: typeof row?.frozen_at === 'string' ? row.frozen_at : '',
    };
  } catch (err) {
    if (allowMissingTable && String(err?.message ?? err ?? '').includes('no such table')) {
      return { frozen: false, frozen_at: '' };
    }
    throw err;
  }
}

function isFrozenWriteError(err) {
  const message = String(err?.message ?? err ?? '');
  return message.includes('note_writes_frozen');
}

function frozenResponse() {
  return json(
    {
      error: 'note_writes_frozen',
      read_only: true,
      message: 'Notes have moved to unified Sample sync. Legacy /api/note is read-only during migration.',
    },
    { status: 410 },
  );
}

export async function onRequestPut({ request, env }) {
  if (isNoteWriteFrozen(env)) {
    return frozenResponse();
  }

  const d1Freeze = await readD1NoteWriteFreeze(env, { allowMissingTable: true });
  if (d1Freeze.frozen) {
    return frozenResponse();
  }

  const payload = await request.json().catch(() => null);
  if (!payload || typeof payload !== 'object') {
    return json({ error: 'Invalid JSON body.' }, { status: 400 });
  }

  const sampleId = normalizeSampleId(payload.sample_id);
  const noteText = normalizeNoteText(payload.note_text);
  if (!sampleId || noteText === null) {
    return json({ error: 'sample_id and note_text are required.' }, { status: 400 });
  }

  const updatedAt = new Date().toISOString();
  try {
    await env.NOTE_DB.prepare(
      `
        INSERT INTO sample_notes (sample_id, note_text, updated_at)
        VALUES (?1, ?2, ?3)
        ON CONFLICT(sample_id) DO UPDATE SET
          note_text = excluded.note_text,
          updated_at = excluded.updated_at
      `,
    )
      .bind(sampleId, noteText, updatedAt)
      .run();
  } catch (err) {
    if (isFrozenWriteError(err)) {
      return frozenResponse();
    }
    throw err;
  }

  return json({
    sample_id: sampleId,
    note_text: noteText,
    updated_at: updatedAt,
  });
}
