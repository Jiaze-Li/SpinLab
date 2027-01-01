import test from 'node:test';
import assert from 'node:assert/strict';

import { onRequestGet as getNote, onRequestPut as putNote } from '../functions/api/note.js';
import { onRequestGet as exportNotes } from '../functions/api/desktop/notes-export.js';

function createMockNoteDb(initialRows = [], { initialFrozen = false, countOverride = null } = {}) {
  const rows = new Map(initialRows.map((r) => [r.sample_id, { ...r }]));
  const freezeState = {
    id: 1,
    frozen: initialFrozen ? 1 : 0,
    frozen_at: initialFrozen ? '2026-12-03T00:00:00Z' : '',
  };

  function prepare(sql) {
    let args = [];
    const stmt = {
      bind(...values) {
        args = values;
        return stmt;
      },
      async first() {
        if (sql.includes('FROM note_write_freeze')) {
          return { ...freezeState };
        }
        if (sql.includes('COUNT(*) AS row_count FROM sample_notes')) {
          return { row_count: countOverride ?? rows.size };
        }
        if (sql.includes('WHERE sample_id = ?1')) {
          return rows.get(args[0]) ?? null;
        }
        return null;
      },
      async all() {
        if (sql.includes('FROM note_write_freeze')) {
          return { results: [{ ...freezeState }] };
        }
        if (sql.includes('COUNT(*) AS row_count FROM sample_notes')) {
          return { results: [{ row_count: countOverride ?? rows.size }] };
        }
        if (sql.includes('FROM sample_notes')) {
          const sorted = [...rows.values()].sort((a, b) => a.sample_id.localeCompare(b.sample_id));
          return { results: sorted };
        }
        return { results: [] };
      },
      async run() {
        if (sql.includes('INSERT INTO note_write_freeze')) {
          const [frozenAt] = args;
          if (freezeState.frozen !== 1 || !freezeState.frozen_at) {
            freezeState.frozen_at = String(frozenAt ?? '');
          }
          freezeState.frozen = 1;
          return { meta: { changes: 1 } };
        }
        if (sql.includes('INSERT INTO sample_notes')) {
          // Simulate SQLite BEFORE INSERT / BEFORE UPDATE trigger on sample_notes
          if (freezeState.frozen === 1) {
            throw new Error('D1_ERROR: note_writes_frozen');
          }
          const [sample_id, note_text, updated_at] = args;
          rows.set(sample_id, { sample_id, note_text, updated_at });
          return { meta: { changes: 1 } };
        }
        return { meta: { changes: 0 } };
      },
    };
    return stmt;
  }

  return {
    rows,
    freezeState,
    prepare,
    async batch(statements) {
      const results = [];
      for (const stmt of statements) {
        results.push(await stmt.all());
      }
      return results;
    },
  };
}

test('PUT /api/note remains writable when NOTE_WRITE_FROZEN is unset, and returns 410 read-only when frozen', async () => {
  const db = createMockNoteDb([
    { sample_id: 'smp_1', note_text: 'Initial note', updated_at: '2026-12-01T00:00:00Z' },
  ]);

  const openRes = await putNote({
    request: new Request('https://example.test/api/note', {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ sample_id: 'smp_1', note_text: 'Updated before freeze' }),
    }),
    env: { NOTE_DB: db },
  });
  assert.equal(openRes.status, 200);
  assert.equal(db.rows.get('smp_1').note_text, 'Updated before freeze');

  const frozenEnv = { NOTE_DB: db, NOTE_WRITE_FROZEN: 'true' };
  const frozenPut = await putNote({
    request: new Request('https://example.test/api/note', {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ sample_id: 'smp_1', note_text: 'Should be blocked' }),
    }),
    env: frozenEnv,
  });
  assert.equal(frozenPut.status, 410);
  const frozenBody = await frozenPut.json();
  assert.equal(frozenBody.error, 'note_writes_frozen');
  assert.equal(frozenBody.read_only, true);
  assert.equal(db.rows.get('smp_1').note_text, 'Updated before freeze');

  const frozenGet = await getNote({
    request: new Request('https://example.test/api/note?sample_id=smp_1'),
    env: frozenEnv,
  });
  assert.equal(frozenGet.status, 200);
  const getBody = await frozenGet.json();
  assert.equal(getBody.note_text, 'Updated before freeze');
});

test('GET /api/desktop/notes-export requires Desktop Service Auth, NOTE_WRITE_FROZEN, and drained writes', async () => {
  const db = createMockNoteDb([
    { sample_id: 'smp_b', note_text: 'Note B', updated_at: '2026-12-02T00:00:00Z' },
    { sample_id: 'smp_a', note_text: 'Note A', updated_at: '2026-12-01T00:00:00Z' },
  ]);
  const unfrozenEnv = {
    NOTE_DB: db,
    DESKTOP_SERVICE_CLIENT_IDS: 'desktop-svc-id',
    DESKTOP_SERVICE_CLIENT_SECRETS: 'desktop-svc-secret',
  };

  const unauth = await exportNotes({
    request: new Request('https://example.test/api/desktop/notes-export'),
    env: unfrozenEnv,
  });
  assert.equal(unauth.status, 403);

  const notFrozen = await exportNotes({
    request: new Request('https://example.test/api/desktop/notes-export', {
      headers: {
        'CF-Access-Client-Id': 'desktop-svc-id',
        'CF-Access-Client-Secret': 'desktop-svc-secret',
      },
    }),
    env: unfrozenEnv,
  });
  assert.equal(notFrozen.status, 409);
  const notFrozenBody = await notFrozen.json();
  assert.equal(notFrozenBody.error, 'note_writes_not_frozen');

  const frozenEnv = {
    ...unfrozenEnv,
    NOTE_WRITE_FROZEN: 'true',
  };
  const auth = await exportNotes({
    request: new Request('https://example.test/api/desktop/notes-export', {
      headers: {
        'CF-Access-Client-Id': 'desktop-svc-id',
        'CF-Access-Client-Secret': 'desktop-svc-secret',
      },
    }),
    env: frozenEnv,
  });
  assert.equal(auth.status, 200);
  const body = await auth.json();
  assert.equal(body.frozen, true);
  assert.equal(body.drained, true);
  assert.equal(body.in_flight_writes, 0);
  assert.equal(body.rowCount, 2);
  assert.deepEqual(
    body.rows.map((r) => r.sample_id),
    ['smp_a', 'smp_b'],
  );
  assert.equal(body.freeze_scope, 'd1');
  assert.equal(db.freezeState.frozen, 1);
});

test('D1 freeze blocks writes from another Worker instance even when its env NOTE_WRITE_FROZEN is unset', async () => {
  const db = createMockNoteDb([
    { sample_id: 'smp_1', note_text: 'Before freeze', updated_at: '2026-12-01T00:00:00Z' },
  ]);

  const instanceBEnv = {
    NOTE_DB: db,
    NOTE_WRITE_FROZEN: 'true',
    DESKTOP_SERVICE_CLIENT_IDS: 'desktop-svc-id',
    DESKTOP_SERVICE_CLIENT_SECRETS: 'desktop-svc-secret',
  };
  const exportRes = await exportNotes({
    request: new Request('https://example.test/api/desktop/notes-export', {
      headers: {
        'CF-Access-Client-Id': 'desktop-svc-id',
        'CF-Access-Client-Secret': 'desktop-svc-secret',
      },
    }),
    env: instanceBEnv,
  });
  assert.equal(exportRes.status, 200);
  assert.equal(db.freezeState.frozen, 1);

  // Instance A still has NOTE_WRITE_FROZEN unset in its isolate env,
  // but D1 note_write_freeze blocks it across isolates.
  const instanceAEnv = { NOTE_DB: db };
  const stalePut = await putNote({
    request: new Request('https://example.test/api/note', {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ sample_id: 'smp_1', note_text: 'Stale isolate write' }),
    }),
    env: instanceAEnv,
  });
  assert.equal(stalePut.status, 410);
  const body = await stalePut.json();
  assert.equal(body.error, 'note_writes_frozen');
  assert.equal(db.rows.get('smp_1').note_text, 'Before freeze');
});

test('D1 trigger abort during in-flight PUT /api/note returns 410 and leaves sample_notes unchanged', async () => {
  const baseDb = createMockNoteDb([
    { sample_id: 'smp_1', note_text: 'Original', updated_at: '2026-12-01T00:00:00Z' },
  ]);
  // Simulate race: pre-write read sees frozen=0, then another instance freezes D1 before INSERT runs.
  const racingDb = {
    ...baseDb,
    prepare(sql) {
      const stmt = baseDb.prepare(sql);
      if (sql.includes('INSERT INTO sample_notes')) {
        const wrapper = {
          ...stmt,
          bind(...values) {
            stmt.bind(...values);
            return wrapper;
          },
          async run() {
            baseDb.freezeState.frozen = 1;
            return stmt.run();
          },
        };
        return wrapper;
      }
      return stmt;
    },
  };

  const res = await putNote({
    request: new Request('https://example.test/api/note', {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ sample_id: 'smp_1', note_text: 'Mid-flight write' }),
    }),
    env: { NOTE_DB: racingDb },
  });
  assert.equal(res.status, 410);
  const body = await res.json();
  assert.equal(body.error, 'note_writes_frozen');
  assert.equal(baseDb.rows.get('smp_1').note_text, 'Original');
});

test('GET /api/desktop/notes-export fails closed with 500 when declared row count mismatches exported rows', async () => {
  const db = createMockNoteDb(
    [{ sample_id: 'smp_a', note_text: 'Note A', updated_at: '2026-12-01T00:00:00Z' }],
    { initialFrozen: true, countOverride: 99 },
  );
  const res = await exportNotes({
    request: new Request('https://example.test/api/desktop/notes-export', {
      headers: {
        'CF-Access-Client-Id': 'desktop-svc-id',
        'CF-Access-Client-Secret': 'desktop-svc-secret',
      },
    }),
    env: {
      NOTE_DB: db,
      DESKTOP_SERVICE_CLIENT_IDS: 'desktop-svc-id',
      DESKTOP_SERVICE_CLIENT_SECRETS: 'desktop-svc-secret',
    },
  });
  assert.equal(res.status, 500);
  const body = await res.json();
  assert.equal(body.error, 'backup_integrity_check_failed');
  assert.equal(body.declared_row_count, 99);
  assert.equal(body.actual_row_count, 1);
});

test('PUT /api/note remains writable if migration 0004 is not yet applied, while notes-export fails closed', async () => {
  const baseDb = createMockNoteDb();
  const pre0004Db = {
    ...baseDb,
    prepare(sql) {
      const stmt = baseDb.prepare(sql);
      if (sql.includes('note_write_freeze')) {
        return {
          ...stmt,
          bind(...values) {
            stmt.bind(...values);
            return this;
          },
          async first() {
            throw new Error('D1_ERROR: no such table: note_write_freeze');
          },
          async run() {
            throw new Error('D1_ERROR: no such table: note_write_freeze');
          },
        };
      }
      return stmt;
    },
  };

  const putRes = await putNote({
    request: new Request('https://example.test/api/note', {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ sample_id: 'smp_1', note_text: 'Pre-0004 note' }),
    }),
    env: { NOTE_DB: pre0004Db },
  });
  assert.equal(putRes.status, 200);
  assert.equal(baseDb.rows.get('smp_1').note_text, 'Pre-0004 note');

  await assert.rejects(
    () =>
      exportNotes({
        request: new Request('https://example.test/api/desktop/notes-export', {
          headers: {
            'CF-Access-Client-Id': 'desktop-svc-id',
            'CF-Access-Client-Secret': 'desktop-svc-secret',
          },
        }),
        env: {
          NOTE_DB: pre0004Db,
          NOTE_WRITE_FROZEN: 'true',
          DESKTOP_SERVICE_CLIENT_IDS: 'desktop-svc-id',
          DESKTOP_SERVICE_CLIENT_SECRETS: 'desktop-svc-secret',
        },
      }),
    /no such table: note_write_freeze/,
  );
});
