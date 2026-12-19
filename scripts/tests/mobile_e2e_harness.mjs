// Real Headless Chrome + Real Swift Desktop E2E & Fault-Injection harness for SpinLab Mobile Phase 1.
import assert from 'node:assert/strict';
import http from 'node:http';
import { spawn, spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, extname } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { pathToFileURL } from 'node:url';

const [publicDir, webRepoDir, chromePath, libDir, repoRoot] = process.argv.slice(2);
if (!publicDir || !webRepoDir || !chromePath || !libDir || !repoRoot) {
  console.error('Usage: node mobile_e2e_harness.mjs <publicDir> <webRepoDir> <chromePath> <libDir> <repoRoot>');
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

async function openTab(url, { offline = false } = {}) {
  const { targetId } = await cdp.send('Target.createTarget', { url: 'about:blank' });
  const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
  await cdp.send('Page.enable', {}, sessionId);
  await cdp.send('Runtime.enable', {}, sessionId);
  await cdp.send('Network.enable', {}, sessionId);
  if (offline) {
    await cdp.send('Network.emulateNetworkConditions', {
      offline: true, latency: 0, downloadThroughput: 0, uploadThroughput: 0,
    }, sessionId);
  }
  await cdp.send('Page.navigate', { url }, sessionId);
  for (let i = 0; i < 40; i++) {
    const ready = await cdp.evalExpr(sessionId, 'document.readyState === "complete"');
    if (ready) break;
    await new Promise((r) => setTimeout(r, 100));
  }
  await new Promise((r) => setTimeout(r, 400));
  return { targetId, sessionId };
}

try {
  // 1. Load new-sample.html online once so Service Worker installs & caches App Shell + data/new_sample_form.json
  const tab1 = await openTab(`${baseUrl}/new-sample.html`);
  const swReady = await cdp.evalExpr(tab1.sessionId, `navigator.serviceWorker.ready.then(() => true)`);
  assert.equal(swReady, true, 'Service Worker must become ready');
  // Reload once so SW controls the client and caches data/new_sample_form.json
  await cdp.send('Page.reload', { ignoreCache: false }, tab1.sessionId);
  await new Promise((r) => setTimeout(r, 500));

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

  // 2. True browser offline: Network.emulateNetworkConditions({ offline: true })
  await cdp.send('Network.emulateNetworkConditions', {
    offline: true, latency: 0, downloadThroughput: 0, uploadThroughput: 0,
  }, tab1.sessionId);

  await cdp.evalExpr(tab1.sessionId, `document.getElementById('submit-button').click()`);
  await new Promise((r) => setTimeout(r, 400));
  // Verify form is locked after confirm!
  const isLocked = await cdp.evalExpr(tab1.sessionId, `document.getElementById('batchNumber').disabled`);
  assert.equal(isLocked, true, 'Form inputs must be locked after confirmation');
  // Repeat submit click while offline!
  await cdp.evalExpr(tab1.sessionId, `document.getElementById('submit-button').click()`);
  await new Promise((r) => setTimeout(r, 300));

  const outboxAfterDoubleClick = await cdp.evalExpr(tab1.sessionId, `window.SpinLabMobileStore.listOutbox()`);
  assert.equal(outboxAfterDoubleClick.length, 1, 'Double click Submit must produce exactly 1 outbox record');
  assert.equal(outboxAfterDoubleClick[0].status, 'local_confirmed');
  const savedOpId = outboxAfterDoubleClick[0].operation_id;
  const savedHash = outboxAfterDoubleClick[0].operation_hash;

  // 3. Close tab & open a brand new tab WHILE COMPLETELY OFFLINE -> Service Worker must serve shell + cached JSON!
  await cdp.send('Target.closeTarget', { targetId: tab1.targetId });
  const tab2 = await openTab(`${baseUrl}/new-sample.html`, { offline: true });
  const outboxAfterReopen = await cdp.evalExpr(tab2.sessionId, `window.SpinLabMobileStore.listOutbox()`);
  assert.equal(outboxAfterReopen.length, 1);
  assert.equal(outboxAfterReopen[0].operation_id, savedOpId);
  assert.equal(outboxAfterReopen[0].operation_hash, savedHash);

  // 4. Reconnect, click Retry -> single D1 row!
  await cdp.send('Network.emulateNetworkConditions', {
    offline: false, latency: 0, downloadThroughput: -1, uploadThroughput: -1,
  }, tab2.sessionId);
  await cdp.evalExpr(tab2.sessionId, `document.querySelector('[data-op-retry]')?.click()`);
  await new Promise((r) => setTimeout(r, 400));

  const d1Rows = db.prepare('SELECT operation_id, status FROM pending_operations').all();
  assert.equal(d1Rows.length, 1);
  assert.equal(d1Rows[0].operation_id, savedOpId);
  assert.equal(d1Rows[0].status, 'accepted');

  // 5. Real Swift Desktop pickup -> writes sample.json + phone_ops_log.json -> HTTP ACK applied!
  const desktopLibDir = mkdtempSync(join(tmpdir(), 'spinlab-swift-e2e-lib-'));
  const swiftRes = await new Promise((resolve) => {
    const child = spawn(
      'swift',
      ['test', '--filter', 'PhoneOpsUnifiedWritebackTests/liveHttpDesktopRoundTrip'],
      {
        cwd: repoRoot,
        env: {
          ...process.env,
          SPINLAB_E2E_SERVER_URL: baseUrl,
          SPINLAB_E2E_LIBRARY_DIR: desktopLibDir,
          SPINLAB_E2E_LIBRARY_ID: '11111111-2222-4333-8444-555555555555',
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
  try {
    assert.equal(swiftRes.status, 0, `Swift liveHttpDesktopRoundTrip failed:\n${swiftRes.stdout}\n${swiftRes.stderr}`);
    assert.equal(existsSync(join(desktopLibDir, '_spinlab/phone_ops_log.json')), true, 'phone_ops_log.json must exist on disk');
  } finally {
    try { rmSync(desktopLibDir, { recursive: true, force: true }); } catch {}
  }

  const d1AfterSwift = db.prepare('SELECT status FROM pending_operations WHERE operation_id = ?').get(savedOpId);
  assert.equal(d1AfterSwift?.status, 'applied', 'D1 row must be applied by real Swift Desktop');

  // 6. Mobile polls status -> UI shows "Saved in SpinLab"
  await cdp.send('Target.closeTarget', { targetId: tab2.targetId });
  const tabSaved = await openTab(`${baseUrl}/new-sample.html`);
  const outboxText = await cdp.evalExpr(tabSaved.sessionId, `document.getElementById('outbox-list').textContent`);
  assert.ok(outboxText.includes('Saved in SpinLab'), `Expected Saved in SpinLab in: ${outboxText}`);
  // The page was exported before the Desktop saved the sample: not on the page yet.
  const reportPath = join(publicDir, 'data/export_report.json');
  const report = existsSync(reportPath) ? JSON.parse(readFileSync(reportPath, 'utf8')) : {};
  writeFileSync(reportPath, JSON.stringify({ ...report, exportedAt: '2000-01-01T00:00:00Z' }));
  await cdp.send('Target.closeTarget', { targetId: tabSaved.targetId });
  const tabBefore = await openTab(`${baseUrl}/new-sample.html`);
  const beforeText = await cdp.evalExpr(tabBefore.sessionId, `document.getElementById('outbox-list').textContent`);
  assert.ok(beforeText.includes('page updating'), `Expected page updating before a publish in: ${beforeText}`);
  await cdp.send('Target.closeTarget', { targetId: tabBefore.targetId });
  // 6b. SpinLab publishes after saving it -> the phone shows it as on the page.
  writeFileSync(reportPath, JSON.stringify({ ...report, exportedAt: new Date(Date.now() + 60000).toISOString().replace(/\.\d+Z$/, 'Z') }));
  const tabPublished = await openTab(`${baseUrl}/new-sample.html`);
  const publishedText = await cdp.evalExpr(tabPublished.sessionId, `document.getElementById('outbox-list').textContent`);
  assert.ok(publishedText.includes('on this page'), `Expected on this page after a publish in: ${publishedText}`);
  await cdp.send('Target.closeTarget', { targetId: tabPublished.targetId });
  const tab3 = await openTab(`${baseUrl}/new-sample.html`);

  // 7. Draft isolation across two Libraries
  await cdp.evalExpr(tab3.sessionId, `(function(){
    const el = document.getElementById('batchNumber');
    el.value = '111';
    el.dispatchEvent(new Event('input', {bubbles:true}));
  })()`);
  await new Promise((r) => setTimeout(r, 200));
  await cdp.send('Target.closeTarget', { targetId: tab3.targetId });

  const formPath = join(publicDir, 'data/new_sample_form.json');
  const formJson = JSON.parse(readFileSync(formPath, 'utf8'));
  formJson.libraryId = '22222222-3333-4444-8555-666666666666';
  writeFileSync(formPath, JSON.stringify(formJson));

  const tabLibB = await openTab(`${baseUrl}/new-sample.html`);
  await cdp.evalExpr(tabLibB.sessionId, `(function(){
    const el = document.getElementById('batchNumber');
    el.value = '222';
    el.dispatchEvent(new Event('input', {bubbles:true}));
  })()`);
  await new Promise((r) => setTimeout(r, 200));
  const drafts = await cdp.evalExpr(tabLibB.sessionId, `window.SpinLabMobileStore.listDrafts()`);
  assert.equal(drafts.length, 2, 'Drafts for Library A and Library B must be isolated and both preserved');
  await cdp.send('Target.closeTarget', { targetId: tabLibB.targetId });

  // 8. Growth target-switch draft restoration & drafts list visibility
  const tabGrowth = await openTab(`${baseUrl}/growth.html`);
  await cdp.evalExpr(tabGrowth.sessionId, `(function(){
    const mode = document.getElementById('mode');
    mode.value = 'edit';
    mode.dispatchEvent(new Event('change', {bubbles:true}));
  })()`);
  await new Promise((r) => setTimeout(r, 250));
  await cdp.evalExpr(tabGrowth.sessionId, `(function(){
    const input = document.getElementById('gf-temp');
    if (input) { input.value = '777'; input.dispatchEvent(new Event('input', {bubbles:true})); }
  })()`);
  await new Promise((r) => setTimeout(r, 250));
  // Switch to add mode firing real browser order (input THEN change) and verify '777' does not leak into add!
  await cdp.evalExpr(tabGrowth.sessionId, `(function(){
    const mode = document.getElementById('mode');
    mode.value = 'add';
    mode.dispatchEvent(new Event('input', {bubbles:true}));
    mode.dispatchEvent(new Event('change', {bubbles:true}));
  })()`);
  await new Promise((r) => setTimeout(r, 250));
  const addTempOnSwitch = await cdp.evalExpr(tabGrowth.sessionId, `document.getElementById('gf-temp')?.value`);
  assert.notEqual(addTempOnSwitch, '777', 'Switching target must not leak old target values into new target');
  await cdp.evalExpr(tabGrowth.sessionId, `(function(){
    const input = document.getElementById('gf-temp');
    if (input) { input.value = '666'; input.dispatchEvent(new Event('input', {bubbles:true})); }
  })()`);
  await new Promise((r) => setTimeout(r, 250));
  // Switch back to edit mode firing input THEN change -> must restore '777', not overwrite with '666'!
  await cdp.evalExpr(tabGrowth.sessionId, `(function(){
    const mode = document.getElementById('mode');
    mode.value = 'edit';
    mode.dispatchEvent(new Event('input', {bubbles:true}));
    mode.dispatchEvent(new Event('change', {bubbles:true}));
  })()`);
  await new Promise((r) => setTimeout(r, 300));
  const restoredTemp = await cdp.evalExpr(tabGrowth.sessionId, `document.getElementById('gf-temp')?.value`);
  assert.equal(restoredTemp, '777', 'Switching back to edit target must restore its saved draft');
  const draftsListCount = await cdp.evalExpr(tabGrowth.sessionId, `document.querySelectorAll('#drafts-list li').length`);
  assert.equal(draftsListCount, 2, 'Drafts list must display both saved Growth drafts');
  await cdp.send('Target.closeTarget', { targetId: tabGrowth.targetId });

  console.log('MOBILE_CHROME_E2E_PASS');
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
