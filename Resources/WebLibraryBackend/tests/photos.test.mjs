// Run with: node --test tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { DatabaseSync } from 'node:sqlite';
import { computeOperationHash } from '../functions/_lib/jcs.js';
import { sweepPhotoStaging, ORPHAN_AFTER_DAYS } from '../functions/_lib/photos.js';
import { onRequestPost as postOp } from '../functions/api/ops.js';
import { onRequestPut as putPhoto } from '../functions/api/ops/attachment.js';
import { onRequestGet as getDesktopPhoto } from '../functions/api/desktop/ops/attachment.js';
import { onRequestPost as postDesktopAck } from '../functions/api/desktop/ops/ack.js';
import { onRequestGet as getDesktopOps } from '../functions/api/desktop/ops.js';

function makeBucket() {
  const objects = new Map();
  return {
    objects,
    failDeletes: false,
    async put(key, value) {
      objects.set(key, new Uint8Array(value));
      return {};
    },
    async head(key) {
      return objects.has(key) ? { key } : null;
    },
    async get(key) {
      const bytes = objects.get(key);
      return bytes ? { body: bytes } : null;
    },
    async delete(key) {
      if (this.failDeletes) throw new Error('R2 unavailable');
      objects.delete(key);
    },
  };
}

function makeEnv({ cap } = {}) {
  const db = new DatabaseSync(':memory:');
  for (const name of ['0003_pending_operations.sql', '0005_attachment_uploads.sql']) {
    db.exec(readFileSync(new URL(`../migrations/${name}`, import.meta.url), 'utf8'));
  }
  const env = {
    DESKTOP_SERVICE_CLIENT_IDS: 'desktop-svc-1',
    DESKTOP_SERVICE_CLIENT_SECRETS: 'secret-value',
    PHOTO_BUCKET: makeBucket(),
    NOTE_DB: {
      prepare(sql) {
        if (env.failNextSql && env.failNextSql.test(sql)) {
          env.failNextSql = null;
          throw new Error('D1 unavailable');
        }
        let params = [];
        const statement = db.prepare(sql);
        const api = {
          bind(...values) {
            params = values;
            return api;
          },
          async run() {
            const info = statement.run(...params);
            return { meta: { changes: Number(info.changes) } };
          },
          async all() {
            return { results: statement.all(...params) };
          },
        };
        return api;
      },
    },
    _db: db,
  };
  if (cap) env.PHOTO_STAGING_CAP_BYTES = String(cap);
  return env;
}

const DESKTOP_HEADERS = { 'CF-Access-Client-Id': 'desktop-svc-1', 'CF-Access-Client-Secret': 'secret-value' };

function jpeg(size, fill = 7) {
  const bytes = new Uint8Array(size).fill(fill);
  bytes.set([0xff, 0xd8, 0xff, 0xe0]);
  return bytes;
}

const keysFor = (env, operationId) => [...env.PHOTO_BUCKET.objects.keys()].filter((k) => k.startsWith(`staging/${operationId}/`));

const hex = (bytes) => createHash('sha256').update(bytes).digest('hex');

function upload(env, operationId, bytes, { sha = hex(bytes), size = bytes.length } = {}) {
  const url = `https://x/api/ops/attachment?operation_id=${operationId}&sha256=${sha}&byte_size=${size}`;
  return putPhoto({ env, request: new Request(url, { method: 'PUT', body: bytes }) });
}

async function photoOp(operationId, bytes, overrides = {}) {
  const op = {
    operation_id: operationId,
    kind: 'attachmentAdd',
    schema_version: 1,
    target_library_id: 'lib-uuid-1',
    target: { sample_uid: 'smp-1' },
    baseline: {},
    payload: { sha256: hex(bytes), byte_size: bytes.length, original_filename: 'IMG_0001.JPG', caption: 'chip' },
    client_created_at: '2026-12-13T04:00:00Z',
    ...overrides,
  };
  op.operation_hash = await computeOperationHash(op);
  return op;
}

const submit = (env, op) => postOp({ env, request: new Request('https://x/api/ops', { method: 'POST', body: JSON.stringify(op) }) });

function ack(env, operationId, status) {
  return postDesktopAck({
    env,
    request: new Request('https://x/api/desktop/ops/ack', {
      method: 'POST',
      headers: DESKTOP_HEADERS,
      body: JSON.stringify({ operation_id: operationId, status, receipt: { reason_code: status } }),
    }),
  });
}

function download(env, operationId, headers = DESKTOP_HEADERS) {
  return getDesktopPhoto({
    env,
    request: new Request(`https://x/api/desktop/ops/attachment?operation_id=${operationId}`, { headers }),
  });
}

test('a photo goes upload -> operation -> Desktop download -> applied ACK -> bytes deleted', async () => {
  const env = makeEnv();
  const bytes = jpeg(4096);
  const id = 'op-photo-0001';

  assert.equal((await upload(env, id, bytes)).status, 201);
  assert.equal((await submit(env, await photoOp(id, bytes))).status, 201);

  const listed = await (await getDesktopOps({ env, request: new Request('https://x/api/desktop/ops', { headers: DESKTOP_HEADERS }) })).json();
  assert.deepEqual(listed.operations.map((o) => o.kind), ['attachmentAdd']);

  const res = await download(env, id);
  assert.equal(res.status, 200);
  assert.equal(res.headers.get('Content-Type'), 'application/octet-stream');
  const got = new Uint8Array(await res.arrayBuffer());
  assert.deepEqual(got, bytes, 'bytes come back exactly as sent');

  assert.equal((await ack(env, id, 'held')).status, 200);
  assert.equal(env.PHOTO_BUCKET.objects.size, 1, 'a held photo keeps its bytes');

  assert.equal((await ack(env, id, 'applied')).status, 200);
  assert.equal(env.PHOTO_BUCKET.objects.size, 0, 'applied ACK deletes the bytes');
  assert.equal((await download(env, id)).status, 410);
});

test('the operation is refused until its photo is uploaded, and retries are idempotent', async () => {
  const env = makeEnv();
  const bytes = jpeg(2048);
  const id = 'op-photo-0002';
  const op = await photoOp(id, bytes);

  const early = await submit(env, op);
  assert.equal(early.status, 409);
  assert.equal((await early.json()).error, 'photo_not_uploaded');

  assert.equal((await upload(env, id, bytes)).status, 201);
  const again = await upload(env, id, bytes);
  assert.equal(again.status, 200);
  assert.equal((await again.json()).duplicate, true);

  assert.equal((await submit(env, op)).status, 201);
  assert.equal((await submit(env, op)).status, 200, 'resubmitting is a duplicate, not a second photo');

  await ack(env, id, 'applied');
  // A late retry after Desktop filed the photo does not store it again or create a new operation.
  const late = await upload(env, id, bytes);
  assert.equal((await late.json()).status, 'released');
  const lateOp = await (await submit(env, op)).json();
  assert.equal(lateOp.status, 'applied');
  assert.equal(env.PHOTO_BUCKET.objects.size, 0);
  assert.equal(env._db.prepare('SELECT COUNT(*) AS n FROM pending_operations').get().n, 1);
});

test('uploads reject wrong bytes, unsupported types and oversize photos', async () => {
  const env = makeEnv();
  const bytes = jpeg(1024);

  const tampered = await upload(env, 'op-photo-0003', bytes, { sha: hex(jpeg(1024, 9)) });
  assert.equal((await tampered.json()).error, 'photo_hash_mismatch');

  const short = await upload(env, 'op-photo-0003', bytes, { size: 2000 });
  assert.equal((await short.json()).error, 'photo_size_mismatch');

  const pdf = new TextEncoder().encode('%PDF-1.7 not a photo at all');
  const pdfRes = await upload(env, 'op-photo-0004', pdf);
  assert.equal(pdfRes.status, 415);

  const big = await upload(env, 'op-photo-0005', bytes, { size: 50 * 1024 * 1024 + 1 });
  assert.equal(big.status, 413);

  assert.equal((await upload(env, 'op-photo-0006', bytes)).status, 201);
  const conflict = await upload(env, 'op-photo-0006', jpeg(1024, 3));
  assert.equal(conflict.status, 409);
  assert.equal(env.PHOTO_BUCKET.objects.size, 1);
});

test('a full photo store refuses new photos only; other submissions still go through', async () => {
  const env = makeEnv({ cap: 5000 });
  const first = jpeg(4000);
  assert.equal((await upload(env, 'op-photo-0007', first)).status, 201);
  await submit(env, await photoOp('op-photo-0007', first));

  const full = await upload(env, 'op-photo-0008', jpeg(2000));
  assert.equal(full.status, 507);
  assert.equal((await full.json()).error, 'photo_storage_full');

  const note = {
    operation_id: 'op-note-0001', kind: 'noteSet', schema_version: 1, target_library_id: 'lib-uuid-1',
    target: { sample_uid: 'smp-1' }, baseline: {}, payload: { body: 'still fine' },
  };
  note.operation_hash = await computeOperationHash(note);
  assert.equal((await submit(env, note)).status, 201);

  // Time never frees an accepted photo; only Desktop's ACK does.
  await sweepPhotoStaging(env, { now: Date.now() + 365 * 86400_000 });
  assert.equal(env.PHOTO_BUCKET.objects.size, 1);
  await ack(env, 'op-photo-0007', 'applied');
  assert.equal((await upload(env, 'op-photo-0008', jpeg(2000))).status, 201);
});

test('rejected and discarded photos are deleted; a failed delete is retried later', async () => {
  const env = makeEnv();
  for (const [id, status] of [['op-photo-0009', 'rejected'], ['op-photo-0010', 'discarded']]) {
    const bytes = jpeg(512, id.length);
    await upload(env, id, bytes);
    await submit(env, await photoOp(id, bytes));
    env.PHOTO_BUCKET.failDeletes = true;
    assert.equal((await ack(env, id, status)).status, 200, 'the ACK itself succeeds');
    assert.equal(keysFor(env, id).length, 1);
    env.PHOTO_BUCKET.failDeletes = false;
    await sweepPhotoStaging(env);
    assert.equal(keysFor(env, id).length, 0);
  }
});

test('uploads that never got an operation are cleaned up after the orphan window, and can be sent again', async () => {
  const env = makeEnv();
  const bytes = jpeg(800);
  const id = 'op-photo-0011';
  await upload(env, id, bytes);

  await sweepPhotoStaging(env, { now: Date.now() + (ORPHAN_AFTER_DAYS - 1) * 86400_000 });
  assert.equal(env.PHOTO_BUCKET.objects.size, 1, 'kept inside the window');

  await sweepPhotoStaging(env, { now: Date.now() + (ORPHAN_AFTER_DAYS + 1) * 86400_000 });
  assert.equal(env.PHOTO_BUCKET.objects.size, 0);
  assert.equal(env._db.prepare('SELECT COUNT(*) AS n FROM attachment_uploads').get().n, 0);

  assert.equal((await upload(env, id, bytes)).status, 201, 'the phone can upload again');
  assert.equal((await submit(env, await photoOp(id, bytes))).status, 201);
});

test('a held photo that Desktop later rejects is released, not left waiting', async () => {
  const env = makeEnv();
  const bytes = jpeg(600);
  const id = 'op-photo-0012';
  await upload(env, id, bytes);
  await submit(env, await photoOp(id, bytes));
  assert.equal((await ack(env, id, 'held')).status, 200);
  assert.equal((await ack(env, id, 'rejected')).status, 200, 'held -> rejected is allowed');
  assert.equal(env.PHOTO_BUCKET.objects.size, 0);
  assert.equal((await ack(env, id, 'applied')).status, 409, 'a finished operation stays finished');
});

test('a failed bookkeeping write after the delete is finished on the next sweep', async () => {
  const env = makeEnv();
  const bytes = jpeg(700);
  const id = 'op-photo-0013';
  await upload(env, id, bytes);
  await submit(env, await photoOp(id, bytes));
  env.failNextSql = /SET released_at = \?2, release_reason = \?3/;
  assert.equal((await ack(env, id, 'applied')).status, 200);
  assert.equal(env.PHOTO_BUCKET.objects.size, 0);
  const row = () => env._db.prepare('SELECT released_at FROM attachment_uploads WHERE operation_id = ?').get(id);
  assert.equal(row().released_at, null, 'the row is still open after the failed write');
  assert.equal(await sweepPhotoStaging(env), 1);
  assert.ok(row().released_at, 'the next sweep records the release');
});

test('a late retry of an upload the orphan sweep already released stores the photo again', async () => {
  const env = makeEnv();
  const bytes = jpeg(900);
  const id = 'op-photo-0014';
  await upload(env, id, bytes);
  const later = Date.now() + (ORPHAN_AFTER_DAYS + 1) * 86400_000;
  // The sweep claims the row but fails to delete its object, so the row stays marked as an orphan.
  env.PHOTO_BUCKET.failDeletes = true;
  await sweepPhotoStaging(env, { now: later });
  env.PHOTO_BUCKET.failDeletes = false;

  const retry = await upload(env, id, bytes);
  assert.equal(retry.status, 201, 'not answered as already done');
  assert.equal(keysFor(env, id).length, 1, 'only the new copy is kept');
  assert.equal((await submit(env, await photoOp(id, bytes))).status, 201);

  // A sweep that still remembers the old orphan cannot touch the new copy.
  await sweepPhotoStaging(env, { now: later });
  assert.equal(keysFor(env, id).length, 1);
  assert.equal((await download(env, id)).status, 200);
});

test('a re-upload after the stored copy went missing replaces it under a new key', async () => {
  const env = makeEnv();
  const bytes = jpeg(1000);
  const id = 'op-photo-0015';
  await upload(env, id, bytes);
  const [oldKey] = keysFor(env, id);
  env.PHOTO_BUCKET.objects.delete(oldKey);
  assert.equal((await upload(env, id, bytes)).status, 201);
  const [newKey] = keysFor(env, id);
  assert.notEqual(newKey, oldKey);
  await submit(env, await photoOp(id, bytes));
  assert.deepEqual(new Uint8Array(await (await download(env, id)).arrayBuffer()), bytes);
});

test('photo endpoints fail closed: no bucket, no Desktop auth, bad payloads', async () => {
  const env = makeEnv();
  const bytes = jpeg(600);
  await upload(env, 'op-photo-0012', bytes);

  assert.equal((await download(env, 'op-photo-0012', {})).status, 403);

  const noSample = await photoOp('op-photo-0012', bytes, { target: {} });
  assert.equal((await submit(env, noSample)).status, 400);

  delete env.PHOTO_BUCKET;
  assert.equal((await upload(env, 'op-photo-0013', bytes)).status, 503);
  assert.equal((await download(env, 'op-photo-0012')).status, 503);
});

test('pending New Samples come from the unified queue, with only the naming fields', async () => {
  const { onRequestGet: getPending } = await import('../functions/api/ops/pending-samples.js');
  const env = makeEnv();
  const op = {
    operation_id: 'op-new-0001', kind: 'newSample', schema_version: 1, target_library_id: 'lib-uuid-1',
    target: { batch_id: 'PN300' }, baseline: {},
    payload: { batch: 'PN300', substrateMaterial: 'STO', substrateOrientation: '001', note: 'private lab note',
      extraSubstrates: [{ material: 'MgO', orientation: '001', treatment: 'anneal' }] },
  };
  op.operation_hash = await computeOperationHash(op);
  assert.equal((await submit(env, op)).status, 201);
  const body = await (await getPending({ env })).json();
  assert.equal(body.submissions.length, 1);
  assert.deepEqual(body.submissions[0].fields, {
    batch: 'PN300', substrateMaterial: 'STO', substrateOrientation: '001',
    extraSubstrates: [{ material: 'MgO', orientation: '001' }],
  });
  await ack(env, 'op-new-0001', 'applied');
  assert.equal((await (await getPending({ env })).json()).submissions.length, 0);
});
