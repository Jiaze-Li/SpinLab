// Real Headless Chrome + Real Swift Desktop E2E & Fault-Injection harness for SpinLab Mobile Phase 3 (Note).
import assert from 'node:assert/strict';
import http from 'node:http';
import { spawn } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, extname } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { pathToFileURL } from 'node:url';

const [publicDir, webRepoDir, chromePath, libDir, repoRoot] = process.argv.slice(2);
if (!publicDir || !webRepoDir || !chromePath || !libDir || !repoRoot) {
  console.error('Usage: node mobile_note_e2e_harness.mjs <publicDir> <webRepoDir> <chromePath> <libDir> <repoRoot>');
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

const server = http.createServer(async (req, res) => {
  const reqUrl = new URL(req.url, 'http://127.0.0.1');
  if (reqUrl.pathname.startsWith('/api/')) {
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

  const rel = reqUrl.pathname === '/' ? 'index.html' : reqUrl.pathname.replace(/^\/+/, '');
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

const profileDir = mkdtempSync(join(tmpdir(), 'spinlab-chrome-note-e2e-'));
const chrome = spawn(chromePath, [
  '--headless=new',
  '--disable-features=MacAppCodeSignClone',
  '--disable-gpu',
  '--no-first-run',
  '--no-default-browser-check',
  '--remote-debugging-port=0',
  `--user-data-dir=${profileDir}`,
  'about:blank',
]);

let wsUrl = null;
for (let attempt = 0; attempt < 50; attempt += 1) {
  await new Promise((r) => setTimeout(r, 150));
  const activePortPath = join(profileDir, 'DevToolsActivePort');
  if (!existsSync(activePortPath)) continue;
  const [devPort] = readFileSync(activePortPath, 'utf8').trim().split('\n');
  const res = await fetch(`http://127.0.0.1:${devPort}/json/version`);
  if (res.ok) {
    const info = await res.json();
    wsUrl = info.webSocketDebuggerUrl;
    break;
  }
}
if (!wsUrl) {
  chrome.kill('SIGKILL');
  server.close();
  rmSync(profileDir, { recursive: true, force: true });
  throw new Error('Failed to start headless Chrome DevTools');
}

class CDP {
  constructor(url) {
    this.ws = new WebSocket(url);
    this.nextId = 1;
    this.pending = new Map();
    this.ready = new Promise((resolve, reject) => {
      this.ws.addEventListener('open', resolve, { once: true });
      this.ws.addEventListener('error', reject, { once: true });
    });
    this.ws.addEventListener('message', (event) => {
      const msg = JSON.parse(event.data);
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
    const id = this.nextId++;
    const payload = sessionId ? { id, method, params, sessionId } : { id, method, params };
    const promise = new Promise((resolve, reject) => this.pending.set(id, { resolve, reject }));
    this.ws.send(JSON.stringify(payload));
    return promise;
  }
  async evalExpr(sessionId, expression) {
    const res = await this.send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }, sessionId);
    if (res.exceptionDetails) {
      throw new Error(`JS error: ${JSON.stringify(res.exceptionDetails)}`);
    }
    return res.result?.value;
  }
  close() { this.ws.close(); }
}

const cdp = new CDP(wsUrl);

async function openTab(url, { offline = false } = {}) {
  const { targetId } = await cdp.send('Target.createTarget', { url: 'about:blank' });
  const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
  await cdp.send('Page.enable', {}, sessionId);
  await cdp.send('Network.enable', {}, sessionId);
  if (offline) {
    await cdp.send('Network.emulateNetworkConditions', {
      offline: true, latency: 0, downloadThroughput: 0, uploadThroughput: 0,
    }, sessionId);
  }
  await cdp.send('Page.navigate', { url }, sessionId);
  await new Promise((r) => setTimeout(r, 900));
  return { targetId, sessionId };
}

try {
  // 1. Load index.html online so SW caches App Shell & library.json
  const tab1 = await openTab(`${baseUrl}/index.html`);
  await new Promise((r) => setTimeout(r, 700));

  // Verify legacy sample note fallback (metadata.note only, never purpose)
  const sampleAState = await cdp.evalExpr(tab1.sessionId, `
    (() => {
      document.querySelector('[data-sample-key="PN100 - STO"]')?.click();
      return {
        noteText: document.querySelector('.note-text')?.textContent || '',
      };
    })()
  `);
  assert.equal(sampleAState.noteText, 'Legacy note only');

  // 2. Go offline, edit Sample A note (Chinese + multiline), confirm -> close & reopen offline!
  await cdp.send('Network.emulateNetworkConditions', {
    offline: true, latency: 0, downloadThroughput: 0, uploadThroughput: 0,
  }, tab1.sessionId);

  await cdp.evalExpr(tab1.sessionId, `
    (() => {
      document.querySelector('[data-note-action="edit"]')?.click();
      const ed = document.querySelector('[data-note-editor]');
      ed.value = 'Mobile 中文笔记\\nSecond line';
      ed.dispatchEvent(new Event('input', { bubbles: true }));
      document.querySelector('[data-note-action="save"]')?.click();
    })()
  `);
  await new Promise((r) => setTimeout(r, 400));

  const outboxOffline = await cdp.evalExpr(tab1.sessionId, `window.SpinLabMobileStore.listOutbox()`);
  if (outboxOffline.length !== 1) {
    const diag = await cdp.evalExpr(tab1.sessionId, `({ note: state.note, err: document.querySelector('.note-error')?.textContent })`);
    throw new Error('Expected 1 outbox item, got ' + JSON.stringify({ outboxOffline, diag }));
  }
  assert.equal(outboxOffline[0].kind, 'noteSet');
  assert.equal(outboxOffline[0].status, 'local_confirmed');
  assert.equal(outboxOffline[0].payload.note_text, 'Mobile 中文笔记\nSecond line');
  const savedOpId = outboxOffline[0].operation_id;

  // Close & reopen while still offline -> outbox persists
  await cdp.send('Target.closeTarget', { targetId: tab1.targetId });
  const tab2 = await openTab(`${baseUrl}/index.html`, { offline: true });
  const outboxAfterReopen = await cdp.evalExpr(tab2.sessionId, `window.SpinLabMobileStore.listOutbox()`);
  assert.equal(outboxAfterReopen.length, 1);
  assert.equal(outboxAfterReopen[0].operation_id, savedOpId);

  // 3. Reconnect -> Retry -> single D1 row!
  await cdp.send('Network.emulateNetworkConditions', {
    offline: false, latency: 0, downloadThroughput: -1, uploadThroughput: -1,
  }, tab2.sessionId);
  await cdp.evalExpr(tab2.sessionId, `document.querySelector('[data-sample-key="PN100 - STO"]')?.click()`);
  await new Promise((r) => setTimeout(r, 200));
  await cdp.evalExpr(tab2.sessionId, `document.querySelector('[data-note-retry]')?.click()`);
  await new Promise((r) => setTimeout(r, 400));

  const d1Rows = db.prepare('SELECT operation_id, kind, status FROM pending_operations').all();
  assert.equal(d1Rows.length, 1);
  assert.equal(d1Rows[0].kind, 'noteSet');
  assert.equal(d1Rows[0].status, 'accepted');

  // 4. Real Swift Desktop pickup -> writes sample.json.notes + appliedPhoneOps -> HTTP ACK applied!
  const swiftRes = await new Promise((resolve) => {
    const child = spawn(
      'swift',
      ['test', '--filter', 'PhoneNoteWritebackTests/liveHttpNoteDesktopRoundTrip'],
      {
        cwd: repoRoot,
        env: {
          ...process.env,
          SPINLAB_E2E_NOTE_SERVER_URL: baseUrl,
          SPINLAB_E2E_NOTE_LIBRARY_DIR: libDir,
        },
      },
    );
    let stdout = '';
    let stderr = '';
    child.stdout.on('data', (d) => { stdout += d.toString(); });
    child.stderr.on('data', (d) => { stderr += d.toString(); });
    const timer = setTimeout(() => { child.kill('SIGKILL'); }, 120000);
    child.on('close', (status) => {
      clearTimeout(timer);
      resolve({ status, stdout, stderr });
    });
  });
  assert.equal(swiftRes.status, 0, `Swift liveHttpNoteDesktopRoundTrip failed:\n${swiftRes.stdout}\n${swiftRes.stderr}`);

  const diskSample = JSON.parse(readFileSync(join(libDir, 'records/samples/smp_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/sample.json'), 'utf8'));
  assert.equal(diskSample.notes, 'Mobile 中文笔记\nSecond line');
  assert.ok(diskSample.appliedPhoneOps?.some((op) => op.operationId === savedOpId && op.cloudAckedAt), 'appliedPhoneOps must be persisted with cloudAckedAt');

  const d1AfterSwift = db.prepare('SELECT status FROM pending_operations WHERE operation_id = ?').get(savedOpId);
  assert.equal(d1AfterSwift?.status, 'applied', 'D1 row must be applied by real Swift Desktop');

  // 5. Mobile polls status -> UI shows "Saved in SpinLab"
  await cdp.evalExpr(tab2.sessionId, `document.querySelector('[data-note-refresh-status]')?.click()`);
  await new Promise((r) => setTimeout(r, 400));
  const statusText = await cdp.evalExpr(tab2.sessionId, `document.querySelector('[data-note-op-id] .result-outbox-status')?.textContent || ''`);
  assert.ok(statusText.includes('Saved in SpinLab'), `Expected Saved in SpinLab, got: ${statusText}`);

  // 6. A note typed while an older saved draft is still being read must not be replaced by it (#763).
  const tab3 = await openTab(`${baseUrl}/index.html`);
  const typed = await cdp.evalExpr(tab3.sessionId, `(async () => {
    const store = window.SpinLabMobileStore, real = store.loadDraft;
    const waitFor = async (what, ok) => {
      const end = Date.now() + 5000;
      while (!ok()) { if (Date.now() > end) throw new Error('timed out: ' + what); await new Promise((r) => setTimeout(r, 20)); }
    };
    const other = state.library.samples.find((s) => s.id !== state.selectedKey);
    const key = noteDraftKey(state.library.libraryId, other.sampleUID);
    await store.saveDraft(key, { text: 'older draft', baseline: null });
    let release, read = false, done = false;
    const held = new Promise((r) => { release = r; });
    store.loadDraft = async (k) => {
      const saved = await real.call(store, k);
      if (k !== key) return saved;
      read = true; await held; done = true; return saved;
    };
    selectSample(other.id);
    await waitFor('the saved draft was read', () => read);
    enterNoteEditMode();
    const box = () => document.querySelector('[data-note-editor]');
    box().value = 'typed now';
    box().dispatchEvent(new Event('input', { bubbles: true }));
    release();
    await waitFor('the saved draft arrived', () => done);
    await new Promise((r) => setTimeout(r, 50));
    renderMetadata();
    return box().value;
  })()`);
  assert.equal(typed, 'typed now', 'A note typed before the saved draft arrives must not be replaced');
} finally {
  cdp.close();
  chrome.kill('SIGKILL');
  server.close();
  rmSync(profileDir, { recursive: true, force: true });
}
