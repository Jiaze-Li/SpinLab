// Short-message pure-white News feed in real headless Chrome at desktop (1440x900) and phone (390x844) (#936).
//   node scripts/tests/news_browser.mjs <site dir> <captures dir>
import assert from 'node:assert/strict';
import http from 'node:http';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { extname, join, resolve } from 'node:path';
import { startChrome } from '../start_chrome.mjs';

const site = resolve(process.argv[2] ?? '');
const captures = resolve(process.argv[3] ?? '');
assert.ok(process.argv[2] && existsSync(join(site, 'topics.html')), 'usage: news_browser.mjs <site dir> <captures dir>');
mkdirSync(captures, { recursive: true });
const chromePath = process.env.SPINLAB_CHROME ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'application/javascript', '.css': 'text/css', '.json': 'application/json', '.png': 'image/png' };

const server = http.createServer((req, res) => {
  const path = decodeURIComponent(new URL(req.url, 'http://127.0.0.1').pathname);
  const file = join(site, path === '/' ? 'index.html' : path.slice(1));
  if (!existsSync(file) || !file.startsWith(site)) { res.writeHead(404); res.end(); return; }
  res.writeHead(200, { 'Content-Type': MIME[extname(file)] ?? 'application/octet-stream', 'Cache-Control': 'no-store' });
  res.end(readFileSync(file));
});
await new Promise((done) => server.listen(0, '127.0.0.1', done));
const base = `http://127.0.0.1:${server.address().port}`;
const { chrome, wsUrl, output } = await startChrome(chromePath, mkdtempSync(join(tmpdir(), 'spinlab-news-chrome-')));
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

  for (const size of [{ name: 'desktop', width: 1440, height: 900, scale: 1 }, { name: 'phone', width: 390, height: 844, scale: 2 }]) {
    const { browserContextId } = await send('Target.createBrowserContext');
    const { targetId } = await send('Target.createTarget', { url: 'about:blank', browserContextId });
    const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true });
    await send('Runtime.enable', {}, sessionId);
    await send('Emulation.setDeviceMetricsOverride', { width: size.width, height: size.height, deviceScaleFactor: size.scale, mobile: size.name === 'phone' }, sessionId);
    const run = async (body) => {
      const out = await send('Runtime.evaluate', { expression: `(async () => { const $ = (s, r = document) => r.querySelector(s), $$ = (s, r = document) => [...r.querySelectorAll(s)]; ${body} })()`, awaitPromise: true, returnByValue: true }, sessionId);
      if (out.exceptionDetails) throw new Error(out.exceptionDetails.exception?.description ?? 'page error');
      return out.result.value;
    };
    const until = async (cond, what) => {
      for (const end = Date.now() + 15000; Date.now() < end; await sleep(50)) if (await run(`return Boolean(${cond})`).catch(() => false)) return;
      throw new Error(`${size.name}: timed out waiting for ${what}`);
    };
    const shot = async (label) => writeFileSync(join(captures, `${size.name}-${label}.png`), Buffer.from((await send('Page.captureScreenshot', { format: 'png' }, sessionId)).data, 'base64'));
    const check = async (label, fn) => {
      try { await fn(); console.log(`ok   ${size.name}: ${label}`); } catch (err) { process.exitCode = 1; console.log(`FAIL ${size.name}: ${label}\n     ${err.message}`); }
    };

    await send('Page.navigate', { url: `${base}/topics.html` }, sessionId);
    await until(`$('#topics-root')?.dataset.state === 'ready'`, 'News ready');
    await sleep(150);

    await check('Pure white short-message News renders all 5 items with no AI draft badge or Read report button', async () => {
      const seen = await run(`return {
        bodyBg: getComputedStyle(document.body).backgroundColor,
        mainBg: getComputedStyle($('#topics-root')).backgroundColor,
        count: $$('.rs-news-list > li').length,
        hasBadge: Boolean($('.rs-badge')),
        hasReadReport: /Read report/i.test(document.body.innerText),
        hasChip: Boolean($('.rs-chip')),
        textOnlyWithoutThumb: $$('.rs-news-list > li').filter((li) => !li.querySelector('img')).length,
        small: $$('#topics-root *, .site-nav *').filter((n) => [...n.childNodes].some((c) => c.nodeType === 3 && c.textContent.trim()) && n.getClientRects().length && parseFloat(getComputedStyle(n).fontSize) < (size.name === 'desktop' ? 14 : 12)).map((n) => n.textContent.trim().slice(0, 20)),
        mono: $$('#topics-root *').filter((n) => n.getClientRects().length && /mono/i.test(getComputedStyle(n).fontFamily)).length,
        overflow: document.documentElement.scrollWidth - innerWidth,
        bodyText: document.body.innerText,
      }`);
      assert.equal(seen.bodyBg, 'rgb(255, 255, 255)');
      assert.equal(seen.count, 5);
      assert.equal(seen.hasBadge, false, 'AI draft badge must not appear on News');
      assert.equal(seen.hasReadReport, false, 'Read report button must be removed from News');
      assert.equal(seen.hasChip, false, 'No chip pills on News');
      assert.ok(seen.textOnlyWithoutThumb >= 1, 'text-only message has no thumbnail box');
      assert.deepEqual(seen.small, [], 'all visible text >= 12px');
      assert.equal(seen.mono, 0, 'zero monospace font');
      assert.ok(seen.overflow <= 0, `horizontal overflow ${seen.overflow}px`);
      assert.match(seen.bodyText, /marked Paused, remains hidden in Library/);
      assert.doesNotMatch(seen.bodyText, /Long report summary that must not sprawl/);
    });
    await shot('news-all');

    await check('Category tabs filter New data and Analysis notes (legacy Research reports in All only)', async () => {
      await run(`$('[data-cat="new-data"]').click()`);
      await until(`location.search.includes('cat=new-data') && $$('.rs-news-list > li').length === 2`, 'new-data filter');
      await run(`$('[data-cat="analysis-note"]').click()`);
      await until(`location.search.includes('cat=analysis-note') && $$('.rs-news-list > li').length === 2`, 'analysis-note filter');
      if (size.name === 'desktop') await shot('news-filtered');
      await run(`$('[data-cat="all"]').click()`);
      await until(`!location.search.includes('cat=') && $$('.rs-news-list > li').length === 5`, 'all filter');
    });

    await check('Read state persists across reload and Mark all read clears unread count', async () => {
      const before = await run(`return { unreadTab: $('a.rs-tab[data-show="unread"]').textContent, dots: $$('.rs-dot').length }`);
      assert.match(before.unreadTab, /Unread \(5\)/);
      assert.equal(before.dots, 5);
      await run(`$('.rs-news-list > li a[data-news]').addEventListener('click', (e) => e.preventDefault(), { once: true }); $('.rs-news-list > li a[data-news]').click();`);
      await sleep(80);
      await send('Page.reload', {}, sessionId);
      await until(`$('#topics-root')?.dataset.state === 'ready'`, 'reload');
      const afterOne = await run(`return $('a.rs-tab[data-show="unread"]').textContent`);
      assert.match(afterOne, /Unread \(4\)/);
      await run(`$('[data-mark-all]').click()`);
      await until(`$('a.rs-tab[data-show="unread"]').textContent.includes('Unread (0)')`, 'mark all read');
      await run(`$('a.rs-tab[data-show="unread"]').click()`);
      await until(`Boolean($('[data-empty="unread"]'))`, 'empty unread');
      await run(`localStorage.clear()`);
    });

    await check('Folded legacy Research report opens the original report unchanged with AI draft badge', async () => {
      await send('Page.navigate', { url: `${base}/topics.html` }, sessionId);
      await until(`$('#topics-root')?.dataset.state === 'ready'`, 'news reset');
      await run(`$('.rs-news-list h3 a[data-news]').click()`);
      await until(`location.search.includes('topic=top_demo') && Boolean($('.rs-report'))`, 'opened legacy report');
      const seen = await run(`return { badge: Boolean($('.rs-badge')), text: document.body.innerText }`);
      assert.equal(seen.badge, true, 'Research report page keeps AI draft badge untouched');
      assert.match(seen.text, /Long report summary that must not sprawl on News/);
    });

    await check('News links to sample record in Library and excludes raw paths', async () => {
      await send('Page.navigate', { url: `${base}/topics.html` }, sessionId);
      await until(`$('#topics-root')?.dataset.state === 'ready'`, 'news');
      const seen = await run(`return {
        sampleLink: $('a[href*="index.html?sample=PN150-STO110"]')?.getAttribute('href'),
        text: document.body.innerText,
      }`);
      assert.ok(seen.sampleLink);
      assert.doesNotMatch(seen.text, /\/Users\/|\.lvm|\.dat/);
    });
  }
  assert.deepEqual(pageErrors, [], 'no script error on the page');
} catch (error) {
  process.exitCode = 1;
  console.log(`FAIL ${error.stack}`);
} finally {
  chrome.kill();
  server.close();
  setTimeout(() => process.exit(), 1500);
}
