// Real Headless Chrome + Real Swift Desktop E2E & Fault-Injection harness for SpinLab Mobile Phase 2 (Result).
import assert from 'node:assert/strict';
import http from 'node:http';
import { spawn } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, extname } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { pathToFileURL } from 'node:url';
import { startChrome } from '../start_chrome.mjs';

const [publicDir, webRepoDir, chromePath, libDir, repoRoot] = process.argv.slice(2);
if (!publicDir || !webRepoDir || !chromePath || !libDir || !repoRoot) {
  console.error('Usage: node mobile_result_e2e_harness.mjs <publicDir> <webRepoDir> <chromePath> <libDir> <repoRoot>');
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

const profileDir = mkdtempSync(join(tmpdir(), 'spinlab-chrome-res-e2e-'));
const { chrome, wsUrl } = await startChrome(chromePath, profileDir);

class CDP {
  constructor(url) {
    this.ws = new WebSocket(url);
    this.nextId = 1;
    this.pending = new Map();
    this.ready = new Promise((res, rej) => {
      this.ws.addEventListener('open', res, { once: true });
      this.ws.addEventListener('error', rej, { once: true });
    });
    this.ws.addEventListener('message', (ev) => {
      const msg = JSON.parse(ev.data.toString());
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
    const payload = { id, method, params };
    if (sessionId) payload.sessionId = sessionId;
    this.ws.send(JSON.stringify(payload));
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
    });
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
  // 1. Online load index.html so SW caches App Shell & library.json
  const tab1 = await openTab(`${baseUrl}/index.html`);
  await new Promise((r) => setTimeout(r, 700));

  // Select Sample A (smp_a) and verify draft isolation + finite validation
  const pageState1 = await cdp.evalExpr(tab1.sessionId, `
    (() => {
      [...document.querySelectorAll('.ov-card:not([data-open])')].find((card) => card.querySelector('h2').textContent === 'PN100 - STO')?.querySelector('.ov-toggle').click();
      return {
        hasResultSlot: Boolean(document.querySelector('[data-result-input="rdef_rxx"]')),
      };
    })()
  `);
  assert.equal(pageState1.hasResultSlot, true, 'Sample A must show rdef_rxx Result slot');

  // Invalid non-finite input must fail validation without creating outbox item
  await cdp.evalExpr(tab1.sessionId, `
    (() => {
      const inp = document.querySelector('[data-result-input="rdef_rxx"]');
      inp.value = 'not-a-number';
      inp.dispatchEvent(new Event('input', { bubbles: true }));
      document.querySelector('[data-result-confirm="rdef_rxx"]').click();
    })()
  `);
  await new Promise((r) => setTimeout(r, 200));
  const errText = await cdp.evalExpr(tab1.sessionId, `document.querySelector('.result-slot-error')?.textContent || ''`);
  if (!errText.includes('finite number')) {
    // The message is drawn in the click itself, so its absence needs the state of the page to explain it.
    const page = await cdp.evalExpr(tab1.sessionId, `({
      selected: selectedSample()?.id ?? null,
      input: document.querySelector('[data-result-input="rdef_rxx"]')?.value ?? null,
      confirmDisabled: document.querySelector('[data-result-confirm="rdef_rxx"]')?.disabled ?? null,
      status: document.querySelector('#status')?.textContent ?? null,
      panel: document.querySelector('#metadata-body')?.innerText.slice(0, 600) ?? null,
      openForMs: Math.round(performance.now()),
    })`);
    assert.fail(`Expected validation error, got: "${errText}". Page: ${JSON.stringify(page)}`);
  }

  // 2. Go offline, type 0 into Sample A rdef_rxx, Confirm -> close tab & reopen offline!
  await cdp.send('Network.emulateNetworkConditions', {
    offline: true, latency: 0, downloadThroughput: 0, uploadThroughput: 0,
  }, tab1.sessionId);

  await cdp.evalExpr(tab1.sessionId, `
    (() => {
      const inp = document.querySelector('[data-result-input="rdef_rxx"]');
      inp.value = '0';
      inp.dispatchEvent(new Event('input', { bubbles: true }));
      document.querySelector('[data-result-confirm="rdef_rxx"]').click();
    })()
  `);
  await new Promise((r) => setTimeout(r, 400));

  const outboxOffline = await cdp.evalExpr(tab1.sessionId, `window.SpinLabMobileStore.listOutbox()`);
  assert.equal(outboxOffline.length, 1);
  assert.equal(outboxOffline[0].kind, 'resultSet');
  assert.equal(outboxOffline[0].status, 'local_confirmed');
  assert.equal(outboxOffline[0].payload.value, 0);
  const savedOpId = outboxOffline[0].operation_id;
  const savedHash = outboxOffline[0].operation_hash;

  // Close & reopen index.html while still offline
  await cdp.send('Target.closeTarget', { targetId: tab1.targetId });
  const tab2 = await openTab(`${baseUrl}/index.html`, { offline: true });
  const outboxAfterReopen = await cdp.evalExpr(tab2.sessionId, `window.SpinLabMobileStore.listOutbox()`);
  assert.equal(outboxAfterReopen.length, 1);
  assert.equal(outboxAfterReopen[0].operation_id, savedOpId);
  assert.equal(outboxAfterReopen[0].operation_hash, savedHash);

  // 3. Reconnect, select Sample A, click Retry -> single D1 row!
  await cdp.send('Network.emulateNetworkConditions', {
    offline: false, latency: 0, downloadThroughput: -1, uploadThroughput: -1,
  }, tab2.sessionId);
  await cdp.evalExpr(tab2.sessionId, `
    (() => {
      [...document.querySelectorAll('.ov-card:not([data-open])')].find((card) => card.querySelector('h2').textContent === 'PN100 - STO')?.querySelector('.ov-toggle').click();
    })()
  `);
  await new Promise((r) => setTimeout(r, 200));
  await cdp.evalExpr(tab2.sessionId, `document.querySelector('[data-result-retry]')?.click()`);
  await new Promise((r) => setTimeout(r, 400));

  const d1Rows = db.prepare('SELECT operation_id, kind, status FROM pending_operations').all();
  assert.equal(d1Rows.length, 1);
  assert.equal(d1Rows[0].kind, 'resultSet');
  assert.equal(d1Rows[0].status, 'accepted');

  // 4. Real Swift Desktop pickup -> writes sample.json + appliedPhoneOps -> HTTP ACK applied!
  const swiftRes = await new Promise((resolve) => {
    const child = spawn(
      'swift',
      ['test', '--filter', 'PhoneResultWritebackTests/liveHttpResultDesktopRoundTrip'],
      {
        cwd: repoRoot,
        env: {
          ...process.env,
          SPINLAB_E2E_RESULT_SERVER_URL: baseUrl,
          SPINLAB_E2E_RESULT_LIBRARY_DIR: libDir,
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
  assert.equal(swiftRes.status, 0, `Swift liveHttpResultDesktopRoundTrip failed:\n${swiftRes.stdout}\n${swiftRes.stderr}`);

  const diskSample = JSON.parse(readFileSync(join(libDir, 'records/samples/smp_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/sample.json'), 'utf8'));
  assert.equal(diskSample.results?.rdef_rxx?.value, 0);
  assert.ok(diskSample.appliedPhoneOps?.some((op) => op.operationId === savedOpId && op.cloudAckedAt), 'appliedPhoneOps must be persisted with cloudAckedAt');

  const d1AfterSwift = db.prepare('SELECT status FROM pending_operations WHERE operation_id = ?').get(savedOpId);
  assert.equal(d1AfterSwift?.status, 'applied', 'D1 row must be applied by real Swift Desktop');

  // 5. Mobile polls status -> UI shows "Saved in SpinLab"
  await cdp.evalExpr(tab2.sessionId, `document.querySelector('[data-result-refresh-status]')?.click()`);
  await new Promise((r) => setTimeout(r, 400));
  const statusText = await cdp.evalExpr(tab2.sessionId, `document.querySelector('.result-outbox-status')?.textContent || ''`);
  assert.ok(statusText.includes('Saved in SpinLab'), `Expected Saved in SpinLab, got: ${statusText}`);

  // 6. P1-1 & P1-2 regression:
  //    - Draft preserves original baseline (unit: Ω) even if catalog updates to kΩ before Confirm.
  //    - Queuing a second offline edit for the same slot preserves the first local_confirmed outbox record.
  await cdp.send('Network.emulateNetworkConditions', {
    offline: true, latency: 0, downloadThroughput: 0, uploadThroughput: 0,
  }, tab2.sessionId);
  await cdp.evalExpr(tab2.sessionId, `
    (() => {
      selectSample('PN100 - MgO');
    })()
  `);
  await new Promise((r) => setTimeout(r, 200));
  const selectedUid = await cdp.evalExpr(tab2.sessionId, `selectedSample()?.sampleUID`);
  assert.equal(selectedUid, 'smp_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb', 'Must switch to PN100 - MgO');
  await cdp.evalExpr(tab2.sessionId, `
    (() => {
      const inp = document.querySelector('[data-result-input="rdef_rxx"]');
      inp.value = '520';
      inp.dispatchEvent(new Event('input', { bubbles: true }));
    })()
  `);
  await new Promise((r) => setTimeout(r, 200));
  // Simulate catalog unit changing from Ω to kΩ while draft is waiting
  await cdp.evalExpr(tab2.sessionId, `
    (() => {
      state.library.resultCatalog.definitions[0].unit = 'kΩ';
      renderMetadata();
    })()
  `);
  await new Promise((r) => setTimeout(r, 200));
  await cdp.evalExpr(tab2.sessionId, `document.querySelector('[data-result-confirm="rdef_rxx"]').click()`);
  await new Promise((r) => setTimeout(r, 300));
  // Queue a second offline correction for the same slot
  await cdp.evalExpr(tab2.sessionId, `
    (() => {
      const inp = document.querySelector('[data-result-input="rdef_rxx"]');
      inp.value = '530';
      inp.dispatchEvent(new Event('input', { bubbles: true }));
      document.querySelector('[data-result-confirm="rdef_rxx"]').click();
    })()
  `);
  await new Promise((r) => setTimeout(r, 300));

  const outboxFinal = await cdp.evalExpr(tab2.sessionId, `window.SpinLabMobileStore.listOutbox()`);
  const mgoOps = outboxFinal.filter((item) => item.target?.sample_uid === 'smp_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb');
  assert.equal(mgoOps.length, 2, 'Both offline edits must be preserved in outbox without deleting the first');
  const op520 = mgoOps.find((item) => item.payload?.value === 520);
  assert.equal(op520?.baseline?.expected_unit, 'Ω', 'Draft baseline unit must remain Ω, not silently adopt kΩ');
  assert.equal(op520?.baseline?.expected_name, 'Rxx', 'Draft baseline name must be recorded');

  // 7. A number typed while the saved draft is still being read must stay in the box (#763).
  const tab3 = await openTab(`${baseUrl}/index.html`);
  const typed = await cdp.evalExpr(tab3.sessionId, `(async () => {
    const store = window.SpinLabMobileStore, real = store.loadDraft;
    const waitFor = async (what, ok) => {
      const end = Date.now() + 5000;
      while (!ok()) { if (Date.now() > end) throw new Error('timed out: ' + what); await new Promise((r) => setTimeout(r, 20)); }
    };
    let release, read = 0, done = 0;
    const held = new Promise((r) => { release = r; });
    store.loadDraft = async (key) => {
      const saved = await real.call(store, key);
      if (!key.startsWith('result:')) return saved;
      read += 1; await held; done += 1; return saved;
    };
    const other = state.library.samples.find((s) => s.id !== state.selectedKey);
    selectSample(other.id);
    await waitFor('the saved draft was read', () => read > 0);
    const box = () => document.querySelector('[data-result-input="rdef_rxx"]');
    box().value = '640';
    box().dispatchEvent(new Event('input', { bubbles: true }));
    release();
    await waitFor('the saved draft arrived', () => done === read);
    await new Promise((r) => setTimeout(r, 50));
    renderMetadata();
    return box().value;
  })()`);
  assert.equal(typed, '640', 'A number typed before the saved draft arrives must not be erased');

  console.log('MOBILE_RESULT_CHROME_E2E_PASS');
} finally {
  cdp.close();
  chrome.kill('SIGKILL');
  server.closeAllConnections();
  server.close();
  try { rmSync(profileDir, { recursive: true, force: true }); } catch {}
}
