// Run with: node --test tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { onRequestGet, onRequestPost, onRequestPut } from '../functions/api/samples.js';

// Minimal D1 stand-in on top of node:sqlite, running the real migration.
function makeEnv() {
  const db = new DatabaseSync(':memory:');
  db.exec(readFileSync(new URL('../migrations/0002_pending_samples.sql', import.meta.url), 'utf8'));
  return {
    DESKTOP_SERVICE_CLIENT_IDS: 'desktop-svc-1',
    DESKTOP_SERVICE_CLIENT_SECRETS: 'secret-value',
    NOTE_DB: {
      prepare(sql) {
        let params = [];
        const statement = db.prepare(sql);
        const api = {
          bind(...values) { params = values; return api; },
          async run() {
            const info = statement.run(...params);
            return { meta: { changes: Number(info.changes) } };
          },
          async all() { return { results: statement.all(...params) }; },
        };
        return api;
      },
    },
  };
}

const fields = {
  batch: 'PN200', growthMaterial: 'SRO',
  substrateMaterial: 'STO', substrateOrientation: '001', substrateTreatment: '',
};
const post = (env, body) => onRequestPost({
  env, request: new Request('https://x/api/samples', { method: 'POST', body: JSON.stringify(body) }),
});
const put = (env, body) => onRequestPut({
  env,
  request: new Request('https://x/api/samples', {
    method: 'PUT',
    headers: {
      'CF-Access-Client-Id': 'desktop-svc-1',
      'CF-Access-Client-Secret': 'secret-value',
    },
    body: JSON.stringify(body),
  }),
});

test('a submission is stored and listed', async () => {
  const env = makeEnv();
  const res = await post(env, { submission_id: 'abc-12345678', fields });
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), { submission_id: 'abc-12345678', status: 'submitted', duplicate: false });
  const list = await (await onRequestGet({ env })).json();
  assert.equal(list.submissions.length, 1);
  assert.equal(list.submissions[0].fields.batch, 'PN200');
});

test('the same submission id twice keeps one row and still answers submitted', async () => {
  const env = makeEnv();
  await post(env, { submission_id: 'abc-12345678', fields });
  const again = await post(env, { submission_id: 'abc-12345678', fields: { ...fields, batch: 'CHANGED' } });
  assert.equal(again.status, 200);
  const body = await again.json();
  assert.equal(body.status, 'submitted');
  assert.equal(body.duplicate, true);
  const list = await (await onRequestGet({ env })).json();
  assert.equal(list.submissions.length, 1);
  assert.equal(list.submissions[0].fields.batch, 'PN200');
});

test('invalid submissions are rejected', async () => {
  const env = makeEnv();
  for (const body of [
    { fields },
    { submission_id: 'short', fields },
    { submission_id: 'has space 12345', fields },
    { submission_id: 'abc-12345678' },
    { submission_id: 'abc-12345678', fields: { ...fields, batch: '  ' } },
    { submission_id: 'abc-12345678', fields: { ...fields, growthMaterial: 5 } },
    { submission_id: 'abc-12345678', fields: [] },
  ]) {
    assert.equal((await post(env, body)).status, 400, JSON.stringify(body));
  }
  const notJson = await onRequestPost({ env, request: new Request('https://x', { method: 'POST', body: 'nope' }) });
  assert.equal(notJson.status, 400);
  const tooBig = await post(env, { submission_id: 'abc-12345678', fields: { ...fields, note: 'x'.repeat(20000) } });
  assert.equal(tooBig.status, 400);
  // 5000 four-byte characters are only 5000 characters but 20000 bytes: over the 16 KiB limit.
  const multibyte = await post(env, { submission_id: 'abc-12345678', fields: { ...fields, note: '😀'.repeat(5000) } });
  assert.equal(multibyte.status, 400);
  assert.equal((await (await onRequestGet({ env })).json()).submissions.length, 0);
});

test('a received submission leaves the list but a late resend cannot bring it back', async () => {
  const env = makeEnv();
  await post(env, { submission_id: 'abc-12345678', fields });
  assert.equal((await put(env, { submission_id: 'abc-12345678' })).status, 200);
  assert.equal((await (await onRequestGet({ env })).json()).submissions.length, 0);
  const resend = await post(env, { submission_id: 'abc-12345678', fields });
  assert.equal((await resend.json()).status, 'submitted');
  assert.equal((await (await onRequestGet({ env })).json()).submissions.length, 0);
});

test('marking an unknown id received is a 404, marking twice is fine', async () => {
  const env = makeEnv();
  assert.equal((await put(env, { submission_id: 'nope-12345678' })).status, 404);
  await post(env, { submission_id: 'abc-12345678', fields });
  assert.equal((await put(env, { submission_id: 'abc-12345678' })).status, 200);
  assert.equal((await put(env, { submission_id: 'abc-12345678' })).status, 200);
});

test('PUT /api/samples rejects unauthenticated or wrong-secret callers with 403', async () => {
  const env = makeEnv();
  const unauth = await onRequestPut({
    env,
    request: new Request('https://x/api/samples', {
      method: 'PUT',
      body: JSON.stringify({ submission_id: 'abc-12345678' }),
    }),
  });
  assert.equal(unauth.status, 403);
  const badSecret = await onRequestPut({
    env,
    request: new Request('https://x/api/samples', {
      method: 'PUT',
      headers: { 'CF-Access-Client-Id': 'desktop-svc-1', 'CF-Access-Client-Secret': 'wrong' },
      body: JSON.stringify({ submission_id: 'abc-12345678' }),
    }),
  });
  assert.equal(badSecret.status, 403);
});
