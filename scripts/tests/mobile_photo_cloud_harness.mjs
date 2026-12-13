import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { createHash, webcrypto } from 'node:crypto';
import { DatabaseSync } from 'node:sqlite';

// Phone photo sending (#263) against the real SpinLab-Web-Library functions, with an in-memory D1 and R2.
const [spinlab, web] = [process.env.SPINLAB, process.env.WEB];
const { onRequestPost: postOp } = await import(`${web}/functions/api/ops.js`);
const { onRequestPut: putPhoto } = await import(`${web}/functions/api/ops/attachment.js`);
const { onRequestGet: getPhoto } = await import(`${web}/functions/api/desktop/ops/attachment.js`);
const { onRequestPost: ack } = await import(`${web}/functions/api/desktop/ops/ack.js`);

function env(cap) {
  const db = new DatabaseSync(':memory:');
  for (const n of ['0003_pending_operations.sql', '0005_attachment_uploads.sql']) db.exec(readFileSync(`${web}/migrations/${n}`, 'utf8'));
  const objects = new Map();
  return {
    DESKTOP_SERVICE_CLIENT_IDS: 'd', DESKTOP_SERVICE_CLIENT_SECRETS: 's', PHOTO_STAGING_CAP_BYTES: cap ? String(cap) : undefined,
    PHOTO_BUCKET: { objects, async put(k, v) { objects.set(k, new Uint8Array(v)); }, async head(k) { return objects.has(k) ? {} : null; },
      async get(k) { return objects.has(k) ? { body: objects.get(k) } : null; }, async delete(k) { objects.delete(k); } },
    NOTE_DB: { prepare(sql) { const st = db.prepare(sql); let p = []; const api = { bind(...v) { p = v; return api; },
      async run() { return { meta: { changes: Number(st.run(...p).changes) } }; }, async all() { return { results: st.all(...p) }; } }; return api; } },
  };
}

function loadPhone() {
  const window = { crypto: webcrypto };
  const ctx = vm.createContext({ window, crypto: webcrypto, TextEncoder, Uint8Array, Uint32Array, DataView, Date, String, Array, encodeURIComponent, console });
  for (const f of ['op-crypto.js', 'photo-upload.js']) vm.runInContext(readFileSync(`${spinlab}/Resources/WebLibraryTemplate/${f}`, 'utf8'), ctx);
  return window;
}

function fakeStore(e, online) {
  const rows = new Map();
  const call = async (url, init) => {
    if (!online.value) throw new TypeError('Failed to fetch');
    const request = new Request(new URL(url, 'https://x/'), init);
    const path = new URL(request.url).pathname;
    if (path === '/api/ops/attachment') return putPhoto({ env: e, request });
    if (path === '/api/ops') return postOp({ env: e, request });
    return new Response('nf', { status: 404 });
  };
  return {
    rows, call,
    async updateOutboxRecord(id, patch) { rows.set(id, { ...rows.get(id), ...patch }); },
    async postOperation(record) {
      const { status: _s, receipt: _r, summary: _m, ...wire } = record;
      const res = await call('./api/ops', { method: 'POST', body: JSON.stringify(wire) });
      if (res.status === 409) { await this.updateOutboxRecord(record.operation_id, { status: 'conflict' }); return { ok: false }; }
      if (!res.ok) throw new Error(`Server answered ${res.status}`);
      const body = await res.json();
      await this.updateOutboxRecord(record.operation_id, { status: body.status });
      return { ok: true, status: body.status };
    },
  };
}

async function prepared(w, bytes, name = 'IMG_1.HEIC') {
  const file = { name, size: bytes.length, lastModified: 1765600000000, async arrayBuffer() { return bytes.buffer.slice(0); } };
  const read = await w.SpinLabPhotoUpload.readPhoto(file);
  assert.equal(read.ok, true);
  const env = w.SpinLabPhotoUpload.makeEnvelope({ libraryId: 'lib-1', publishVersion: 'pub_1', sampleUID: 'smp-1', file, sha256: read.sha256, byteSize: read.bytes.length, caption: ' chip A ' });
  env.operation_hash = await w.SpinLabOpCrypto.computeOperationHash(env);
  return { env, read };
}

const heic = (n, fill = 1) => { const b = new Uint8Array(n).fill(fill); b.set([0, 0, 0, 24, 0x66, 0x74, 0x79, 0x70, 0x68, 0x65, 0x69, 0x63]); return b; };

test('phone page sends a photo; Desktop gets the exact bytes; offline and full storage are visible, not lost', async () => {
  const w = loadPhone();
  const e = env(30000);
  const online = { value: false };
  const store = fakeStore(e, online);
  const { env: rec, read } = await prepared(w, heic(20000));
  assert.equal(rec.payload.caption, 'chip A');
  assert.equal(read.sha256, createHash('sha256').update(read.bytes).digest('hex'));

  assert.equal(await w.SpinLabPhotoUpload.send(store, rec, read.bytes, store.call), 'photo_sending', 'offline stays on the page');
  online.value = true;
  assert.equal(await w.SpinLabPhotoUpload.send(store, rec, read.bytes, store.call), 'accepted');
  assert.equal(await w.SpinLabPhotoUpload.send(store, rec, read.bytes, store.call), 'accepted', 'a repeat is a duplicate');

  const dl = await getPhoto({ env: e, request: new Request(`https://x/api/desktop/ops/attachment?operation_id=${rec.operation_id}`, { headers: { 'CF-Access-Client-Id': 'd', 'CF-Access-Client-Secret': 's' } }) });
  assert.deepEqual(new Uint8Array(await dl.arrayBuffer()), read.bytes);

  const second = await prepared(w, heic(20000, 2), 'IMG_2.HEIC');
  assert.equal(await w.SpinLabPhotoUpload.send(store, second.env, second.read.bytes, store.call), 'photo_waiting_space');
  await ack({ env: e, request: new Request('https://x/api/desktop/ops/ack', { method: 'POST', headers: { 'CF-Access-Client-Id': 'd', 'CF-Access-Client-Secret': 's' }, body: JSON.stringify({ operation_id: rec.operation_id, status: 'applied' }) }) });
  assert.equal(await w.SpinLabPhotoUpload.send(store, second.env, second.read.bytes, store.call), 'accepted', 'sent once Desktop filed the first');
});

test('phone refuses non-photos and oversize files before sending anything', async () => {
  const w = loadPhone();
  const pdf = new TextEncoder().encode('%PDF-1.4 hello');
  const r1 = await w.SpinLabPhotoUpload.readPhoto({ name: 'a.pdf', size: pdf.length, async arrayBuffer() { return pdf.buffer; } });
  assert.equal(r1.ok, false);
  const r2 = await w.SpinLabPhotoUpload.readPhoto({ name: 'big.jpg', size: 50 * 1024 * 1024 + 1, async arrayBuffer() { throw new Error('not read'); } });
  assert.equal(r2.ok, false);
});

test('a photo whose page closed offers Dismiss only: no Retry or Export, because its bytes are gone', () => {
  const window = {};
  const ctx = vm.createContext({ window, console, Date, String, Array });
  vm.runInContext(readFileSync(`${spinlab}/Resources/WebLibraryTemplate/mobile-store.js`, 'utf8'), ctx);
  const actions = window.SpinLabMobileStore.rowActions({ kind: 'attachmentAdd', status: 'photo_not_sent' });
  assert.deepEqual({ ...actions }, { retry: false, exportJson: false, dismiss: true });
});
