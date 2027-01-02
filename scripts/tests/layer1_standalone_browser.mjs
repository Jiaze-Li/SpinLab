// Real Chrome verification that Layer 1 (home, Library, Overview, Compare, New Data News)
// runs cleanly when both topics.html and research/ are removed.
//   node scripts/tests/layer1_standalone_browser.mjs <site dir>
import assert from 'node:assert/strict';
import http from 'node:http';
import { existsSync, mkdtempSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { extname, join, resolve } from 'node:path';
import { startChrome } from '../start_chrome.mjs';

const site = resolve(process.argv[2] ?? '');
assert.ok(process.argv[2] && existsSync(join(site, 'news.html')), 'usage: layer1_standalone_browser.mjs <site dir>');
assert.ok(!existsSync(join(site, 'topics.html')), 'topics.html must be removed for standalone test');
assert.ok(!existsSync(join(site, 'research')), 'research/ must be removed for standalone test');

const chromePath = process.env.SPINLAB_CHROME ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript',
  '.css': 'text/css',
  '.json': 'application/json',
  '.png': 'image/png',
};

const notFound = [];
const server = http.createServer((req, res) => {
  const path = decodeURIComponent(new URL(req.url, 'http://127.0.0.1').pathname);
  const file = join(site, path === '/' ? 'index.html' : path.slice(1));
  if (!existsSync(file) || !file.startsWith(site)) {
    notFound.push(path);
    res.writeHead(404);
    res.end();
    return;
  }
  res.writeHead(200, { 'Content-Type': MIME[extname(file)] ?? 'application/octet-stream', 'Cache-Control': 'no-store' });
  res.end(readFileSync(file));
});
await new Promise((done) => server.listen(0, '127.0.0.1', done));
const base = `http://127.0.0.1:${server.address().port}`;
const { chrome, wsUrl, output } = await startChrome(chromePath, mkdtempSync(join(tmpdir(), 'spinlab-l1-standalone-')));
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
const pending = new Map();
const pageErrors = [];
let nextId = 1, ws;
const send = (method, params = {}, sessionId) => new Promise((done, fail) => {
  const id = nextId++;
  const timer = setTimeout(() => fail(new Error(`${method} timed out. Chrome: ${output()}`)), 20000);
  pending.set(id, (msg) => { clearTimeout(timer); if (msg.error) fail(new Error(msg.error.message)); else done(msg.result); });
  ws.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
});

try {
  ws = new WebSocket(wsUrl);
  await new Promise((done, fail) => { ws.onopen = done; ws.onerror = fail; });
  ws.onmessage = ({ data }) => {
    const msg = JSON.parse(data);
    if (msg.method === 'Runtime.exceptionThrown') pageErrors.push(msg.params.exceptionDetails.exception?.description ?? msg.params.exceptionDetails.text);
    if (msg.id && pending.has(msg.id)) { pending.get(msg.id)(msg); pending.delete(msg.id); }
  };

  const { browserContextId } = await send('Target.createBrowserContext');
  const { targetId } = await send('Target.createTarget', { url: 'about:blank', browserContextId });
  const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true });
  await send('Runtime.enable', {}, sessionId);
  await send('Emulation.setDeviceMetricsOverride', { width: 1440, height: 900, deviceScaleFactor: 1, mobile: false }, sessionId);
  const run = async (body) => {
    const out = await send('Runtime.evaluate', { expression: `(async () => { const $ = (s, r = document) => r.querySelector(s), $$ = (s, r = document) => [...r.querySelectorAll(s)]; ${body} })()`, awaitPromise: true, returnByValue: true }, sessionId);
    if (out.exceptionDetails) throw new Error(out.exceptionDetails.exception?.description ?? 'page error');
    return out.result.value;
  };
  const until = async (cond, what) => {
    for (const end = Date.now() + 15000; Date.now() < end; await sleep(50)) if (await run(`return Boolean(${cond})`).catch(() => false)) return;
    throw new Error(`timed out waiting for ${what}`);
  };
  const check = async (label, fn) => {
    try { await fn(); console.log(`ok   ${label}`); }
    catch (err) { process.exitCode = 1; console.log(`FAIL ${label}\n     ${err.message}`); }
  };

  await check('home / redirects to standalone news.html and renders New Data News', async () => {
    await send('Page.navigate', { url: `${base}/` }, sessionId);
    await until(`location.pathname.endsWith('/news.html') && $('#news-root')?.dataset.state === 'ready'`, 'standalone news ready');
    const seen = await run(`return { count: $$('.rs-news-list > li').length, text: document.body.innerText, hasNav: Boolean($('.site-nav')) }`);
    assert.ok(seen.count >= 1, 'expected at least 1 news item');
    assert.equal(seen.hasNav, true, 'expected site nav');
    assert.doesNotMatch(seen.text, /404/);
  });

  await check('Library link from News loads Library List view', async () => {
    await run(`$('.site-nav a[href*="index.html"]').click();`);
    await until(`location.pathname.endsWith('/index.html') && $$('.ov-card').length >= 1`, 'Library loaded');
    const cards = await run(`return $$('.ov-card:not([hidden])').length`);
    assert.ok(cards >= 1);
  });

  await check('Overview (Scan by plot) renders sample data', async () => {
    await run(`$('#library-mode-tabs button[data-view="scan"]').click();`);
    await until(`!$('#ov-scan-bar').hidden`, 'scan bar visible');
    const vis = await run(`return $$('.ov-card:not([hidden])').length`);
    assert.ok(vis >= 1);
  });

  await check('Library shows only List and Plots modes (no Compare)', async () => {
    const info = await run(`return { tabs: $$('#library-mode-tabs button').map(b => b.textContent.trim()), hasCompare: Boolean($('[data-view="compare"]')) }`);
    assert.deepEqual(info.tabs, ['List', 'Plots']);
    assert.equal(info.hasCompare, false);
    await run(`$('#library-mode-tabs button[data-view="list"]').click();`);
    await until(`$('#ov-scan-bar').hidden`, 'scan bar hidden in List mode');
  });

  await check('clicking News from Library opens news.html without 404', async () => {
    await run(`$('.site-nav a[href="./news.html"]').click();`);
    await until(`location.pathname.endsWith('/news.html') && $('#news-root')?.dataset.state === 'ready'`, 'News reloaded');
    const hasFilter = await run(`return Boolean($('[data-cat="new-data"]'))`);
    assert.equal(hasFilter, true);
    await run(`$('[data-cat="new-data"]').click();`);
    await until(`location.pathname.endsWith('/news.html') && location.search.includes('cat=new-data')`, 'new-data category stays on news.html');
  });

  assert.deepEqual(pageErrors, [], `unexpected page errors: ${pageErrors.join('; ')}`);
  const unexpected404s = notFound.filter((p) => !p.startsWith('/api/') && p !== '/research/index.json' && p !== '/favicon.ico' && p !== '/topics.html');
  assert.deepEqual(unexpected404s, [], `unexpected 404 paths: ${unexpected404s.join(', ')}`);
} catch (error) {
  process.exitCode = 1;
  console.log(`FAIL ${error.stack}`);
} finally {
  ws?.close();
  chrome.kill();
  server.close();
  setTimeout(() => process.exit(), 1500);
}
