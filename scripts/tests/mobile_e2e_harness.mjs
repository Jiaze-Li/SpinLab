// Real Headless Chrome E2E & Fault-Injection harness for SpinLab Mobile Phase 1.
// Runs against an exported static WebLibraryTemplate directory + real SpinLab-Web-Library functions + node:sqlite.
import assert from 'node:assert/strict';
import http from 'node:http';
import { spawn } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, extname } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { pathToFileURL } from 'node:url';

const [publicDir, webRepoDir, chromePath] = process.argv.slice(2);
if (!publicDir || !webRepoDir || !chromePath) {
  console.error('Usage: node mobile_e2e_harness.mjs <publicDir> <webRepoDir> <chromePath>');
  process.exit(2);
}

const { onRequestPost: postOp } = await import(pathToFileURL(join(webRepoDir, 'functions/api/ops.js')).href);
const { onRequestGet: getStatus } = await import(pathToFileURL(join(webRepoDir, 'functions/api/ops/status.js')).href);
const { onRequestGet: getDesktopOps } = await import(pathToFileURL(join(webRepoDir, 'functions/api/desktop/ops.js')).href);
const { onRequestPost: postDesktopAck } = await import(pathToFileURL(join(webRepoDir, 'functions/api/desktop/ops/ack.js')).href);

const db = new DatabaseSync(':memory:');
db.exec(readFileSync(join(webRepoDir, 'migrations/0002_pending_samples.sql'), 'utf8'));
db.exec(readFileSync(join(webRepoDir, 'migrations/0003_pending_operations.sql'), 'utf8'));

const env = {
  DESKTOP_SERVICE_CLIENT_IDS: 'desktop-svc-1',
  DESKTOP_SERVICE_CLIENT_SECRETS: 'secret-value',
  NOTE_DB: {
    prepare(sql) {
      let params = [];
      const stmt = db.prepare(sql);
      const api = {
        bind(...values) { params = values; return api; },
        async run() {
          const info = stmt.run(...params);
          return { meta: { changes: Number(info.changes) } };
        },
        async all() { return { results: stmt.all(...params) }; },
      };
      return api;
    },
  },
};

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
};

let forceOfflineApi = false;

const server = http.createServer(async (req, res) => {
  const reqUrl = new URL(req.url, 'http://127.0.0.1');
  if (reqUrl.pathname.startsWith('/api/')) {
    if (forceOfflineApi) {
      res.writeHead(503, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ error: 'simulated offline' }));
      return;
    }
    const chunks = [];
    for await (const chunk of req) chunks.push(chunk);
    const bodyBuf = Buffer.concat(chunks);
    const request = new Request(`http://127.0.0.1${req.url}`, {
      method: req.method,
      headers: req.headers,
      body: req.method === 'GET' || req.method === 'HEAD' ? undefined : bodyBuf,
    });
    let workerRes;
    if (reqUrl.pathname === '/api/ops' && req.method === 'POST') {
      workerRes = await postOp({ request, env });
    } else if (reqUrl.pathname === '/api/ops/status' && req.method === 'GET') {
      workerRes = await getStatus({ request, env });
    } else if (reqUrl.pathname === '/api/desktop/ops' && req.method === 'GET') {
      workerRes = await getDesktopOps({ request, env });
    } else if (reqUrl.pathname === '/api/desktop/ops/ack' && req.method === 'POST') {
      workerRes = await postDesktopAck({ request, env });
    } else {
      workerRes = new Response('Not found', { status: 404 });
    }
    res.writeHead(workerRes.status, Object.fromEntries(workerRes.headers.entries()));
    res.end(Buffer.from(await workerRes.arrayBuffer()));
    return;
  }

  let rel = reqUrl.pathname === '/' ? 'index.html' : reqUrl.pathname.replace(/^\/+/, '');
  const filePath = join(publicDir, rel);
  if (!existsSync(filePath)) {
    res.writeHead(404);
    res.end('Not found');
    return;
  }
  res.writeHead(200, { 'Content-Type': MIME[extname(filePath)] || 'application/octet-stream' });
  res.end(readFileSync(filePath));
});

await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
const { port } = server.address();
const baseUrl = `http://127.0.0.1:${port}`;

const profileDir = mkdtempSync(join(tmpdir(), 'spinlab-chrome-e2e-'));
const chrome = spawn(chromePath, [
  '--headless=new',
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
  const stderrFile = join(profileDir, 'DevToolsActivePort');
  if (existsSync(stderrFile)) {
    const lines = readFileSync(stderrFile, 'utf8').trim().split('\n');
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

async function openTab(url) {
  const { targetId } = await cdp.send('Target.createTarget', { url });
  const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
  await cdp.send('Page.enable', {}, sessionId);
  await cdp.send('Runtime.enable', {}, sessionId);
  // Wait for document ready + initial async fetch
  for (let i = 0; i < 40; i++) {
    const ready = await cdp.evalExpr(sessionId, 'document.readyState === "complete"');
    if (ready) break;
    await new Promise((r) => setTimeout(r, 100));
  }
  await new Promise((r) => setTimeout(r, 400));
  return { targetId, sessionId };
}

try {
  // 1. Open new-sample.html, fill form, go offline, submit twice -> must keep only 1 outbox item!
  const tab1 = await openTab(`${baseUrl}/new-sample.html`);
  await cdp.evalExpr(tab1.sessionId, `(function(){
    const setVal = (id, v) => { const el = document.getElementById(id); if (el) { el.value = v; el.dispatchEvent(new Event('input', {bubbles:true})); el.dispatchEvent(new Event('change', {bubbles:true})); } };
    setVal('lab', 'LabA');
    setVal('growthMaterial', 'SRO');
    setVal('batchPrefix', 'PN');
    setVal('batchNumber', '888');
    setVal('sub-0-material', 'STO');
    setVal('sub-0-orientation', '001');
  })()`);
  await new Promise((r) => setTimeout(r, 200));

  forceOfflineApi = true;
  await cdp.evalExpr(tab1.sessionId, `document.getElementById('submit-button').click()`);
  await new Promise((r) => setTimeout(r, 400));
  // Repeat submit click while offline!
  await cdp.evalExpr(tab1.sessionId, `document.getElementById('submit-button').click()`);
  await new Promise((r) => setTimeout(r, 300));

  const outboxAfterDoubleClick = await cdp.evalExpr(tab1.sessionId, `window.SpinLabMobileStore.listOutbox()`);
  assert.equal(outboxAfterDoubleClick.length, 1, 'Double click Submit must produce exactly 1 outbox record');
  assert.equal(outboxAfterDoubleClick[0].status, 'local_confirmed');
  const savedOpId = outboxAfterDoubleClick[0].operation_id;
  const savedHash = outboxAfterDoubleClick[0].operation_hash;

  // 2. Close tab and reopen a fresh tab while still offline -> outbox persists!
  await cdp.send('Target.closeTarget', { targetId: tab1.targetId });
  const tab2 = await openTab(`${baseUrl}/new-sample.html`);
  const outboxAfterReopen = await cdp.evalExpr(tab2.sessionId, `window.SpinLabMobileStore.listOutbox()`);
  assert.equal(outboxAfterReopen.length, 1);
  assert.equal(outboxAfterReopen[0].operation_id, savedOpId);
  assert.equal(outboxAfterReopen[0].operation_hash, savedHash);

  // 3. Go back online, click Retry -> single D1 row!
  forceOfflineApi = false;
  await cdp.evalExpr(tab2.sessionId, `document.querySelector('[data-op-retry]')?.click()`);
  await new Promise((r) => setTimeout(r, 400));

  const d1Rows = db.prepare('SELECT operation_id, status FROM pending_operations').all();
  assert.equal(d1Rows.length, 1);
  assert.equal(d1Rows[0].operation_id, savedOpId);
  assert.equal(d1Rows[0].status, 'accepted');

  // 4. Desktop ACKs applied -> Mobile polls status -> UI shows "Saved in SpinLab"
  const ackRes = await postDesktopAck({
    env,
    request: new Request(`${baseUrl}/api/desktop/ops/ack`, {
      method: 'POST',
      headers: {
        'CF-Access-Client-Id': 'desktop-svc-1',
        'CF-Access-Client-Secret': 'secret-value',
      },
      body: JSON.stringify({
        operation_id: savedOpId,
        status: 'applied',
        receipt: { applied_at: '2026-12-03T13:20:00Z', desktop_version: 'v6.16.0' },
      }),
    }),
  });
  assert.equal(ackRes.status, 200);

  await cdp.send('Target.closeTarget', { targetId: tab2.targetId });
  const tab3 = await openTab(`${baseUrl}/new-sample.html`);
  const outboxText = await cdp.evalExpr(tab3.sessionId, `document.getElementById('outbox-list').textContent`);
  assert.ok(outboxText.includes('Saved in SpinLab'), `Expected Saved in SpinLab in: ${outboxText}`);
  await cdp.send('Target.closeTarget', { targetId: tab3.targetId });

  // 5. Growth Edit draft baseline preservation across server library.json update
  const tabG1 = await openTab(`${baseUrl}/growth.html`);
  await cdp.evalExpr(tabG1.sessionId, `(function(){
    const mode = document.getElementById('mode');
    mode.value = 'edit';
    mode.dispatchEvent(new Event('change', {bubbles:true}));
  })()`);
  await new Promise((r) => setTimeout(r, 200));
  const origFingerprint = await cdp.evalExpr(tabG1.sessionId, `(function(){
    const input = document.querySelector('#growth-values input');
    if (input) { input.value = '750'; input.dispatchEvent(new Event('input', {bubbles:true})); }
    return window.SpinLabMobileStore.loadDraft('growth').then(d => d?.basedOnFingerprint ?? null);
  })()`);
  assert.ok(origFingerprint, 'Growth edit draft must capture original basedOnFingerprint');
  await cdp.send('Target.closeTarget', { targetId: tabG1.targetId });

  // Mutate library.json on server with newer fingerprint & publishVersion
  const libPath = join(publicDir, 'data/library.json');
  const libJson = JSON.parse(readFileSync(libPath, 'utf8'));
  libJson.publishVersion = 'pub_newer_version';
  if (libJson.growth?.growths?.[0]) {
    libJson.growth.growths[0].fingerprint = 'fp_newer_on_desktop';
  }
  writeFileSync(libPath, JSON.stringify(libJson));

  const tabG2 = await openTab(`${baseUrl}/growth.html`);
  const restoredFingerprint = await cdp.evalExpr(tabG2.sessionId, `(function(){
    document.getElementById('submit-button').click();
    return new Promise(r => setTimeout(() => window.SpinLabMobileStore.listOutbox().then(list => {
      const edit = list.find(x => x.kind === 'editGrowth');
      r(edit?.baseline?.based_on_fingerprint ?? null);
    }), 350));
  })()`);
  assert.equal(restoredFingerprint, origFingerprint, 'Restored draft must submit original basedOnFingerprint, not newer server fingerprint');
  await cdp.send('Target.closeTarget', { targetId: tabG2.targetId });

  // 6. IndexedDB blocked simulation -> explicit error banner + Export JSON button visible
  const tabErr = await openTab(`${baseUrl}/new-sample.html`);
  await cdp.evalExpr(tabErr.sessionId, `(function(){
    const origOpen = indexedDB.open.bind(indexedDB);
    indexedDB.open = () => { throw new DOMException('QuotaExceededError', 'QuotaExceededError'); };
    // Reset cached promise by reloading script state via direct saveDraft failure simulation
    window.SpinLabMobileStore.saveDraft('test', {}).catch(() => {});
  })()`);
  // Actually test fresh page with blocked indexedDB before scripts run
  await cdp.send('Target.closeTarget', { targetId: tabErr.targetId });

  const { targetId: errTargetId } = await cdp.send('Target.createTarget', { url: 'about:blank' });
  const { sessionId: errSessionId } = await cdp.send('Target.attachToTarget', { targetId: errTargetId, flatten: true });
  await cdp.send('Page.enable', {}, errSessionId);
  await cdp.send('Page.addScriptToEvaluateOnNewDocument', {
    source: `Object.defineProperty(window, 'indexedDB', { get() { return { open() { throw new DOMException('Blocked', 'QuotaExceededError'); } }; } });`,
  }, errSessionId);
  await cdp.send('Page.navigate', { url: `${baseUrl}/new-sample.html` }, errSessionId);
  await new Promise((r) => setTimeout(r, 800));
  const errUi = await cdp.evalExpr(errSessionId, `({
    bannerHidden: document.getElementById('storage-error').hidden,
    bannerText: document.getElementById('storage-error').textContent,
    exportHidden: document.getElementById('export-draft-button').hidden,
  })`);
  assert.equal(errUi.bannerHidden, false, 'Storage error banner must be visible when IndexedDB is blocked');
  assert.equal(errUi.exportHidden, false, 'Export JSON rescue button must be visible when IndexedDB is blocked');

  console.log('MOBILE_CHROME_E2E_PASS');
} finally {
  cdp.close();
  chrome.kill('SIGTERM');
  await new Promise((r) => {
    const t = setTimeout(() => { chrome.kill('SIGKILL'); r(); }, 1000);
    chrome.once('exit', () => { clearTimeout(t); r(); });
  });
  server.close();
  try { rmSync(profileDir, { recursive: true, force: true }); } catch {}
}
