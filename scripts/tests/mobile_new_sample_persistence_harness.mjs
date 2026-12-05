// Headless Chrome E2E regression harness for mobile New Sample persistence, reusable parameters, and receipt compaction.
import assert from 'node:assert/strict';
import http from 'node:http';
import { spawn } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, extname } from 'node:path';

const [legacyPublicDir, v2PublicDir, chromePath] = process.argv.slice(2);
if (!legacyPublicDir || !v2PublicDir || !chromePath) {
  console.error('Usage: node mobile_new_sample_persistence_harness.mjs <legacyPublicDir> <v2PublicDir> <chromePath>');
  process.exit(2);
}

let activePublicDir = legacyPublicDir;
let statusDelayMs = 0;
let forceOfflineOps = false;
const postedOps = [];
const serverStatuses = new Map();

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
};

const server = http.createServer(async (req, res) => {
  const reqUrl = new URL(req.url, 'http://127.0.0.1');
  if (reqUrl.pathname === '/api/ops' && req.method === 'POST') {
    if (forceOfflineOps) {
      res.writeHead(503, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ error: 'offline_simulated' }));
      return;
    }
    const chunks = [];
    for await (const c of req) chunks.push(c);
    const body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
    postedOps.push(body);
    serverStatuses.set(body.operation_id, { operation_id: body.operation_id, status: 'accepted', receipt: null });
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ ok: true, status: 'accepted', receipt: null }));
    return;
  }
  if (reqUrl.pathname === '/api/ops/status' && req.method === 'GET') {
    if (statusDelayMs > 0) await new Promise((r) => setTimeout(r, statusDelayMs));
    const ids = (reqUrl.searchParams.get('ids') || '').split(',').filter(Boolean);
    const operations = ids
      .map((id) => serverStatuses.get(id))
      .filter(Boolean);
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ operations }));
    return;
  }

  const rel = reqUrl.pathname === '/' ? 'index.html' : reqUrl.pathname.replace(/^\/+/, '');
  const filePath = join(activePublicDir, rel);
  if (!existsSync(filePath)) {
    res.writeHead(404);
    res.end('Not found');
    return;
  }
  res.writeHead(200, {
    'Content-Type': MIME[extname(filePath)] || 'application/octet-stream',
    'Cache-Control': 'no-store',
  });
  res.end(readFileSync(filePath));
});

await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
const { port } = server.address();
const baseUrl = `http://127.0.0.1:${port}`;

const profileDir = mkdtempSync(join(tmpdir(), 'spinlab-new-sample-e2e-'));
const chrome = spawn(chromePath, [
  '--headless=new',
  '--disable-features=MacAppCodeSignClone',
  '--disable-gpu',
  '--no-first-run',
  '--no-default-browser-check',
  '--remote-debugging-port=0',
  `--user-data-dir=${profileDir}`,
  'about:blank',
], { stdio: ['ignore', 'pipe', 'pipe'] });

let wsUrl = null;
const start = Date.now();
while (!wsUrl && Date.now() - start < 10000) {
  await new Promise((r) => setTimeout(r, 100));
  const portFile = join(profileDir, 'DevToolsActivePort');
  if (existsSync(portFile)) {
    const lines = readFileSync(portFile, 'utf8').trim().split('\n');
    if (lines.length >= 2) wsUrl = `ws://127.0.0.1:${lines[0]}${lines[1]}`;
  }
}
assert.ok(wsUrl, 'Chrome DevToolsActivePort must appear');

class CDP {
  constructor(url) {
    this.ws = new WebSocket(url);
    this.id = 0;
    this.pending = new Map();
    this.ready = new Promise((resolve, reject) => {
      this.ws.addEventListener('open', resolve);
      this.ws.addEventListener('error', reject);
    });
    this.ws.addEventListener('message', (ev) => {
      const msg = JSON.parse(ev.data);
      if (msg.id && this.pending.has(msg.id)) {
        const { resolve, reject } = this.pending.get(msg.id);
        this.pending.delete(msg.id);
        if (msg.error) reject(new Error(msg.error.message));
        else resolve(msg.result);
      }
    });
  }
  async send(method, params = {}, sessionId = undefined) {
    await this.ready;
    const id = ++this.id;
    const payload = { id, method, params };
    if (sessionId) payload.sessionId = sessionId;
    this.ws.send(JSON.stringify(payload));
    return new Promise((resolve, reject) => this.pending.set(id, { resolve, reject }));
  }
  async evalExpr(sessionId, expression) {
    const res = await this.send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }, sessionId);
    if (res.exceptionDetails) {
      throw new Error(`Browser eval exception: ${JSON.stringify(res.exceptionDetails)}`);
    }
    return res.result?.value;
  }
  close() { this.ws.close(); }
}

const cdp = new CDP(wsUrl);

async function waitForPageReady(sessionId, selector = '#batchNumber') {
  for (let i = 0; i < 60; i++) {
    const ok = await cdp.evalExpr(sessionId, `document.readyState === 'complete' && Boolean(document.querySelector(${JSON.stringify(selector)}))`);
    if (ok) return;
    await new Promise((r) => setTimeout(r, 80));
  }
  throw new Error(`Timed out waiting for ${selector}`);
}

async function openTab(url, selector = '#batchNumber') {
  const { targetId } = await cdp.send('Target.createTarget', { url: 'about:blank' });
  const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
  await cdp.send('Page.enable', {}, sessionId);
  await cdp.send('Runtime.enable', {}, sessionId);
  await cdp.send('Page.navigate', { url }, sessionId);
  await waitForPageReady(sessionId, selector);
  await new Promise((r) => setTimeout(r, 200));
  return { targetId, sessionId };
}

function todayLocal() {
  const now = new Date();
  const m = String(now.getMonth() + 1).padStart(2, '0');
  const d = String(now.getDate()).padStart(2, '0');
  return `${now.getFullYear()}-${m}-${d}`;
}

try {
  // === 1. Legacy form: immediate Library link navigation, repeated navigation, refresh, new tab ===
  const tab1 = await openTab(`${baseUrl}/new-sample.html`);
  await cdp.evalExpr(tab1.sessionId, `(function(){
    const setVal = (id, v) => {
      const el = document.getElementById(id);
      el.value = v;
      el.dispatchEvent(new Event('input', {bubbles:true}));
      el.dispatchEvent(new Event('change', {bubbles:true}));
    };
    setVal('date', '2026-12-01');
    setVal('lab', 'LabA');
    setVal('growthMaterial', 'SRO');
    setVal('batchPrefix', 'PN');
    setVal('batchNumber', '101');
    setVal('sub-0-material', 'STO');
    setVal('sub-0-orientation', '001');
    document.getElementById('add-substrate').click();
    setVal('sub-1-material', 'LAO');
    setVal('sub-1-orientation', '111');
    setVal('num-temperature', '700');
    setVal('num-pressure', '0');
    document.getElementById('hasAttenuator').checked = true;
    document.getElementById('hasAttenuator').dispatchEvent(new Event('change', {bubbles:true}));
    setVal('purpose', 'Thickness series');
    setVal('note', 'Unsubmitted note');
    setVal('rheed-grid', '15');
    // Immediately click Library link without waiting!
    document.querySelector('a.new-sample-back').click();
  })()`);
  await waitForPageReady(tab1.sessionId, 'body');
  await new Promise((r) => setTimeout(r, 250));
  const atLibrary = await cdp.evalExpr(tab1.sessionId, `location.pathname.endsWith('/') || location.pathname.endsWith('/index.html')`);
  assert.equal(atLibrary, true, 'Must have navigated to Library');

  // Reopen New Sample from Library
  await cdp.send('Page.navigate', { url: `${baseUrl}/new-sample.html` }, tab1.sessionId);
  await waitForPageReady(tab1.sessionId);
  await new Promise((r) => setTimeout(r, 250));

  const restoredDraft = await cdp.evalExpr(tab1.sessionId, `({
    date: document.getElementById('date').value,
    lab: document.getElementById('lab').value,
    mat: document.getElementById('growthMaterial').value,
    batch: document.getElementById('batchNumber').value,
    rows: document.querySelectorAll('.substrate-row').length,
    sub1Mat: document.getElementById('sub-1-material').value,
    temp: document.getElementById('num-temperature').value,
    pressure: document.getElementById('num-pressure').value,
    att: document.getElementById('hasAttenuator').checked,
    purpose: document.getElementById('purpose').value,
    note: document.getElementById('note').value,
    rheedGrid: document.getElementById('rheed-grid').value,
  })`);
  assert.deepEqual(restoredDraft, {
    date: '2026-12-01',
    lab: 'LabA',
    mat: 'SRO',
    batch: '101',
    rows: 2,
    sub1Mat: 'LAO',
    temp: '700',
    pressure: '0',
    att: true,
    purpose: 'Thickness series',
    note: 'Unsubmitted note',
    rheedGrid: '15',
  });

  // Reload and open a brand new tab in same profile -> draft must still persist
  await cdp.send('Page.reload', { ignoreCache: true }, tab1.sessionId);
  await waitForPageReady(tab1.sessionId);
  await new Promise((r) => setTimeout(r, 200));
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('num-temperature').value`), '700');

  const tab2 = await openTab(`${baseUrl}/new-sample.html`);
  assert.equal(await cdp.evalExpr(tab2.sessionId, `document.getElementById('batchNumber').value`), '101');
  await cdp.send('Target.closeTarget', { targetId: tab2.targetId });

  // === 2. Confirm submission, New another, Library -> New Sample, controlled-variable next sample ===
  await cdp.evalExpr(tab1.sessionId, `document.getElementById('submit-button').click()`);
  await new Promise((r) => setTimeout(r, 400));
  assert.equal(postedOps.length, 1);
  const op1 = postedOps[0];
  assert.equal(op1.payload.temperature, 700);
  assert.equal(op1.payload.pressure, 0);
  assert.equal(op1.payload.hasAttenuator, true);
  assert.equal(op1.payload.rheed.grid, 15);
  assert.equal(op1.payload.extraSubstrates.length, 1);

  // Click "New another"
  await cdp.evalExpr(tab1.sessionId, `document.getElementById('another-button').click()`);
  await new Promise((r) => setTimeout(r, 200));
  const afterAnother = await cdp.evalExpr(tab1.sessionId, `({
    date: document.getElementById('date').value,
    lab: document.getElementById('lab').value,
    batch: document.getElementById('batchNumber').value,
    rows: document.querySelectorAll('.substrate-row').length,
    sub1Mat: document.getElementById('sub-1-material').value,
    temp: document.getElementById('num-temperature').value,
    pressure: document.getElementById('num-pressure').value,
    att: document.getElementById('hasAttenuator').checked,
    purpose: document.getElementById('purpose').value,
    note: document.getElementById('note').value,
    rheedGrid: document.getElementById('rheed-grid').value,
  })`);
  assert.deepEqual(afterAnother, {
    date: todayLocal(),
    lab: 'LabA',
    batch: '',
    rows: 2,
    sub1Mat: 'LAO',
    temp: '700',
    pressure: '0',
    att: true,
    purpose: 'Thickness series',
    note: '',
    rheedGrid: '15',
  });

  // Navigate to Library and back after confirmation -> same reusable parameters!
  await cdp.evalExpr(tab1.sessionId, `document.querySelector('a.new-sample-back').click()`);
  await waitForPageReady(tab1.sessionId, 'body');
  await cdp.send('Page.navigate', { url: `${baseUrl}/new-sample.html` }, tab1.sessionId);
  await waitForPageReady(tab1.sessionId);
  await new Promise((r) => setTimeout(r, 200));
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('num-temperature').value`), '700');
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('batchNumber').value`), '');

  // Change 1 parameter + batch and submit second sample (offline local_confirmed!)
  forceOfflineOps = true;
  await cdp.evalExpr(tab1.sessionId, `(function(){
    const setVal = (id, v) => { const el = document.getElementById(id); el.value = v; el.dispatchEvent(new Event('input', {bubbles:true})); };
    setVal('batchNumber', '102');
    setVal('num-temperature', '725');
    document.getElementById('submit-button').click();
  })()`);
  await new Promise((r) => setTimeout(r, 400));
  const outboxAfter2 = await cdp.evalExpr(tab1.sessionId, `window.SpinLabMobileStore.listOutbox()`);
  assert.equal(outboxAfter2.length, 2);
  assert.notEqual(outboxAfter2[0].operation_id, outboxAfter2[1].operation_id, 'Fresh operation_id required');
  const op2 = outboxAfter2.find((o) => o.target.batch_id === 'PN102');
  assert.equal(op2.status, 'local_confirmed');
  assert.equal(op2.payload.temperature, 725);
  assert.equal(op2.payload.pressure, 0);
  assert.equal(op2.payload.rheed.grid, 15);
  forceOfflineOps = false;

  // Offline local confirmation MUST have updated reusable snapshot to 725!
  await cdp.evalExpr(tab1.sessionId, `document.getElementById('another-button').click()`);
  await new Promise((r) => setTimeout(r, 150));
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('num-temperature').value`), '725');

  // Validation failure MUST NOT overwrite reusable snapshot!
  await cdp.evalExpr(tab1.sessionId, `(function(){
    const el = document.getElementById('num-temperature');
    el.value = '999';
    el.dispatchEvent(new Event('input', {bubbles:true}));
    document.getElementById('submit-button').click();
  })()`);
  await new Promise((r) => setTimeout(r, 200));
  const errStatus = await cdp.evalExpr(tab1.sessionId, `document.getElementById('submit-status').textContent`);
  assert.ok(errStatus.includes('Not submitted'), `Expected validation error, got: ${errStatus}`);
  await cdp.evalExpr(tab1.sessionId, `document.getElementById('another-button').click()`);
  await new Promise((r) => setTimeout(r, 150));
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('num-temperature').value`), '725');

  // === 3. Draft overrides reusable snapshot (explicit blank, false checkbox, removed middle row) ===
  await cdp.evalExpr(tab1.sessionId, `(function(){
    const setVal = (id, v) => { const el = document.getElementById(id); el.value = v; el.dispatchEvent(new Event('input', {bubbles:true})); };
    setVal('num-temperature', '');
    setVal('purpose', '');
    const att = document.getElementById('hasAttenuator');
    att.checked = false;
    att.dispatchEvent(new Event('change', {bubbles:true}));
    document.querySelector('.substrate-remove[data-remove="1"]').click();
  })()`);
  await new Promise((r) => setTimeout(r, 200));
  await cdp.send('Page.reload', { ignoreCache: true }, tab1.sessionId);
  await waitForPageReady(tab1.sessionId);
  await new Promise((r) => setTimeout(r, 200));
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('num-temperature').value`), '');
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('purpose').value`), '');
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('hasAttenuator').checked`), false);
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.querySelectorAll('.substrate-row').length`), 1);

  // === 4. Early edit during slow receipt polling ===
  statusDelayMs = 800;
  await cdp.send('Page.navigate', { url: `${baseUrl}/new-sample.html` }, tab1.sessionId);
  await waitForPageReady(tab1.sessionId, '#batchNumber');
  // Immediately type before the 800ms /api/ops/status polling resolves!
  await cdp.evalExpr(tab1.sessionId, `(function(){
    const el = document.getElementById('batchNumber');
    el.value = '555';
    el.dispatchEvent(new Event('input', {bubbles:true}));
    document.querySelector('a.new-sample-back').click();
  })()`);
  await waitForPageReady(tab1.sessionId, 'body');
  statusDelayMs = 0;
  await cdp.send('Page.navigate', { url: `${baseUrl}/new-sample.html` }, tab1.sessionId);
  await waitForPageReady(tab1.sessionId);
  await new Promise((r) => setTimeout(r, 200));
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('batchNumber').value`), '555');

  // === 5. Library isolation ===
  const formPathA = join(legacyPublicDir, 'data/new_sample_form.json');
  const formA = JSON.parse(readFileSync(formPathA, 'utf8'));
  const origLibId = formA.libraryId;
  formA.libraryId = '99999999-8888-4777-8666-555555555555';
  writeFileSync(formPathA, JSON.stringify(formA));

  await cdp.send('Page.navigate', { url: `${baseUrl}/new-sample.html` }, tab1.sessionId);
  await waitForPageReady(tab1.sessionId);
  await new Promise((r) => setTimeout(r, 200));
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('batchNumber').value`), '');
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('num-temperature').value`), '');

  formA.libraryId = origLibId;
  writeFileSync(formPathA, JSON.stringify(formA));

  // === 6. Receipt compaction: keep 2 latest applied newSample + all unresolved + other kinds ===
  await cdp.evalExpr(tab1.sessionId, `(async function(){
    const req = indexedDB.open('spinlab-mobile-v1', 1);
    const db = await new Promise((res, rej) => { req.onsuccess = () => res(req.result); req.onerror = () => rej(req.error); });
    const tx = db.transaction(['outbox'], 'readwrite');
    const store = tx.objectStore('outbox');
    store.clear();
    const mk = (id, kind, status, ts, summary) => ({
      operation_id: id, kind, schema_version: 1, target_library_id: 'lib', target: {}, baseline: {}, payload: {},
      operation_hash: 'h_' + id, client_created_at: ts, status, receipt: null, updated_at: ts, summary
    });
    store.put(mk('app-1', 'newSample', 'applied', '2026-12-01T01:00:00Z', 'New Sample · PN1'));
    store.put(mk('app-2', 'newSample', 'applied', '2026-12-01T02:00:00Z', 'New Sample · PN2'));
    store.put(mk('app-3', 'newSample', 'applied', '2026-12-01T03:00:00Z', 'New Sample · PN3'));
    store.put(mk('app-4', 'newSample', 'applied', '2026-12-01T04:00:00Z', 'New Sample · PN4'));
    store.put(mk('loc-1', 'newSample', 'local_confirmed', '2026-12-01T00:10:00Z', 'New Sample · PN_LOC'));
    store.put(mk('acc-1', 'newSample', 'accepted', '2026-12-01T00:20:00Z', 'New Sample · PN_ACC'));
    store.put(mk('hld-1', 'newSample', 'held', '2026-12-01T00:30:00Z', 'New Sample · PN_HLD'));
    store.put(mk('rej-1', 'newSample', 'rejected', '2026-12-01T00:40:00Z', 'New Sample · PN_REJ'));
    store.put(mk('cnf-1', 'newSample', 'conflict', '2026-12-01T00:50:00Z', 'New Sample · PN_CNF'));
    store.put(mk('dsc-1', 'newSample', 'discarded', '2026-12-01T00:55:00Z', 'New Sample · PN_DSC'));
    store.put(mk('unk-1', 'newSample', 'mystery_status', '2026-12-01T00:58:00Z', 'New Sample · PN_UNK'));
    store.put(mk('note-1', 'appendNote', 'applied', '2026-12-01T00:05:00Z', 'Note · PN_NOTE'));
    await new Promise((res, rej) => { tx.oncomplete = res; tx.onerror = rej; });
  })()`);

  await cdp.send('Page.reload', { ignoreCache: true }, tab1.sessionId);
  await waitForPageReady(tab1.sessionId);
  await new Promise((r) => setTimeout(r, 300));

  const outboxAfterPrune = await cdp.evalExpr(tab1.sessionId, `window.SpinLabMobileStore.listOutbox()`);
  const idsAfterPrune = outboxAfterPrune.map((o) => o.operation_id).sort();
  assert.deepEqual(idsAfterPrune, [
    'acc-1', 'app-3', 'app-4', 'cnf-1', 'dsc-1', 'hld-1', 'loc-1', 'note-1', 'rej-1', 'unk-1',
  ]);
  const listText = await cdp.evalExpr(tab1.sessionId, `document.getElementById('outbox-list').textContent`);
  assert.ok(!listText.includes('PN1 —') && !listText.includes('PN2 —'), 'Old applied receipts must not remain');
  assert.ok(listText.includes('PN3') && listText.includes('PN4'), 'Two latest applied receipts must remain');
  assert.ok(listText.includes('PN_LOC') && listText.includes('PN_HLD') && listText.includes('PN_UNK'), 'Unresolved and unknown statuses must remain');

  // === 7. Growth-contract V2 form: reusable parameters, date reset, and schema compatibility ===
  activePublicDir = v2PublicDir;
  await cdp.send('Page.navigate', { url: `${baseUrl}/new-sample.html` }, tab1.sessionId);
  await waitForPageReady(tab1.sessionId, '#gf-temp');
  await new Promise((r) => setTimeout(r, 200));
  await cdp.evalExpr(tab1.sessionId, `(function(){
    const setVal = (id, v) => { const el = document.getElementById(id); el.value = v; el.dispatchEvent(new Event('input', {bubbles:true})); };
    setVal('batchPrefix', 'PN');
    setVal('batchNumber', '201');
    setVal('sub-0-material', 'STO');
    setVal('sub-0-orientation', '001');
    setVal('gf-temp', '680');
    setVal('gf-date', '2026-11-11');
    setVal('purpose', 'V2 controlled run');
    setVal('note', 'V2 sample note');
    document.getElementById('submit-button').click();
  })()`);
  await new Promise((r) => setTimeout(r, 400));

  await cdp.evalExpr(tab1.sessionId, `document.getElementById('another-button').click()`);
  await new Promise((r) => setTimeout(r, 200));
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('gf-temp').value`), '680');
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('gf-date').value`), todayLocal());
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('batchNumber').value`), '');
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('note').value`), '');
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('purpose').value`), 'V2 controlled run');

  // Schema unit change: incompatible unit must NOT carry over old value!
  const v2FormPath = join(v2PublicDir, 'data/new_sample_form.json');
  const v2Form = JSON.parse(readFileSync(v2FormPath, 'utf8'));
  const tempField = v2Form.growthForms[0].fields.find((f) => f.tag === 'temp');
  assert.ok(tempField, 'temp field must exist in V2 form');
  tempField.unit = 'K';
  writeFileSync(v2FormPath, JSON.stringify(v2Form));
  await cdp.send('Page.reload', { ignoreCache: true }, tab1.sessionId);
  await waitForPageReady(tab1.sessionId, '#gf-temp');
  await new Promise((r) => setTimeout(r, 200));
  const unitText = await cdp.evalExpr(tab1.sessionId, `document.querySelector('#gf-temp + .field-unit')?.textContent || ''`);
  assert.equal(unitText, 'K', 'Reloaded V2 form must reflect updated unit K');
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('gf-temp').value`), '');

  // === 8. Regression: delayed draft write vs Submit -> Library -> New Sample, and mutation during confirmToOutbox ===
  activePublicDir = legacyPublicDir;
  await cdp.send('Page.navigate', { url: `${baseUrl}/new-sample.html` }, tab1.sessionId);
  await waitForPageReady(tab1.sessionId, '#batchNumber');
  await new Promise((r) => setTimeout(r, 200));
  await cdp.evalExpr(tab1.sessionId, `(function(){
    const origSave = window.SpinLabMobileStore.saveDraft;
    window.SpinLabMobileStore.saveDraft = async (...args) => {
      await new Promise((r) => setTimeout(r, 150));
      return origSave(...args);
    };
    const origConfirm = window.SpinLabMobileStore.confirmToOutbox;
    window.SpinLabMobileStore.confirmToOutbox = async (...args) => {
      await new Promise((r) => setTimeout(r, 150));
      return origConfirm(...args);
    };
    const setVal = (id, v) => { const el = document.getElementById(id); el.value = v; el.dispatchEvent(new Event('input', {bubbles:true})); };
    setVal('lab', 'LabA');
    setVal('growthMaterial', 'SRO');
    setVal('batchPrefix', 'PN');
    setVal('batchNumber', '301');
    setVal('sub-0-material', 'STO');
    setVal('sub-0-orientation', '001');
    setVal('num-temperature', '715');
    // Immediately submit while saveDraft is still in flight, verify form is locked immediately,
    // and dispatch an input event while confirmToOutbox is in flight!
    document.getElementById('submit-button').click();
    window.__lockedDuringConfirm = document.getElementById('num-temperature').disabled;
    const tempEl = document.getElementById('num-temperature');
    tempEl.value = '999';
    tempEl.dispatchEvent(new Event('input', {bubbles:true}));
  })()`);
  const lockedDuringConfirm = await cdp.evalExpr(tab1.sessionId, `window.__lockedDuringConfirm`);
  assert.equal(lockedDuringConfirm, true, 'Form must be locked immediately when Submit begins');
  await new Promise((r) => setTimeout(r, 500));
  await cdp.evalExpr(tab1.sessionId, `document.querySelector('a.new-sample-back').click()`);
  await waitForPageReady(tab1.sessionId, 'body');
  await cdp.send('Page.navigate', { url: `${baseUrl}/new-sample.html` }, tab1.sessionId);
  await waitForPageReady(tab1.sessionId, '#batchNumber');
  await new Promise((r) => setTimeout(r, 250));
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('batchNumber').value`), '', 'Delayed draft write must not resurrect submitted batchNumber');
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('num-temperature').value`), '715', 'Reusable snapshot must match submitted value, not mid-confirm mutation');
  const draftsAfterSubmit = await cdp.evalExpr(tab1.sessionId, `window.SpinLabMobileStore.listDrafts()`);
  assert.equal(draftsAfterSubmit.filter((d) => d.pageKey === `new-sample:${origLibId}`).length, 0, 'Submitted draft must remain deleted in IDB');

  // === 9. Regression: legacy draft format without substrateRows restores sub-*-* inputs ===
  await cdp.evalExpr(tab1.sessionId, `(async function(){
    localStorage.clear();
    const req = indexedDB.open('spinlab-mobile-v1', 1);
    const db = await new Promise((res, rej) => { req.onsuccess = () => res(req.result); req.onerror = () => rej(req.error); });
    const tx = db.transaction(['drafts'], 'readwrite');
    tx.objectStore('drafts').put({
      pageKey: 'new-sample:' + ${JSON.stringify(origLibId)},
      updatedAt: new Date().toISOString(),
      data: {
        libraryId: ${JSON.stringify(origLibId)},
        extraSubstrates: 2,
        inputs: {
          batchPrefix: 'PN',
          batchNumber: '404',
          'sub-0-material': 'STO',
          'sub-0-orientation': '001',
          'sub-1-material': 'LAO',
          'sub-1-orientation': '111',
        },
      },
    });
    await new Promise((res, rej) => { tx.oncomplete = res; tx.onerror = rej; });
  })()`);
  await cdp.send('Page.reload', { ignoreCache: true }, tab1.sessionId);
  await waitForPageReady(tab1.sessionId, '#batchNumber');
  await new Promise((r) => setTimeout(r, 250));
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('batchNumber').value`), '404');
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.querySelectorAll('.substrate-row').length`), 2);
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('sub-0-material').value`), 'STO');
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('sub-1-material').value`), 'LAO');
  assert.equal(await cdp.evalExpr(tab1.sessionId, `document.getElementById('sub-1-orientation').value`), '111');

  await cdp.send('Target.closeTarget', { targetId: tab1.targetId });
  console.log('MOBILE_NEW_SAMPLE_PERSISTENCE_PASS');
} finally {
  cdp.close();
  chrome.kill('SIGTERM');
  await new Promise((r) => {
    const t = setTimeout(() => { chrome.kill('SIGKILL'); r(); }, 1000);
    chrome.once('exit', () => { clearTimeout(t); r(); });
  });
  server.closeAllConnections?.();
  server.close();
  try { rmSync(profileDir, { recursive: true, force: true }); } catch {}
}
