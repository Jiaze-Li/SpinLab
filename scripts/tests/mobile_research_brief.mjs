// #645: phone-viewport check of the two synthetic findings, from a local static export only.
//   SPINLAB_BRIEF_DEMO_DIR=<dir> swift test --filter MobileResearchBriefTests
//   node scripts/tests/mobile_research_brief.mjs <dir>
// Writes <dir>/<case>/public and phone captures to <dir>/captures, with manifest.json (commit and SHA-256 of each
// capture). Nothing is published or sent anywhere.
import assert from 'node:assert/strict';
import http from 'node:http';
import { execFileSync, spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, extname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const repo = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
const demo = resolve(process.argv[2] ?? '');
assert.ok(process.argv[2] && existsSync(join(demo, 'chart', 'library')), 'usage: mobile_research_brief.mjs <demo dir>');
const shots = {};
const chromePath = process.env.SPINLAB_CHROME ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const VIEW = { width: 390, height: 844 };
const captures = join(demo, 'captures');
mkdirSync(captures, { recursive: true });

const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'application/javascript', '.css': 'text/css', '.json': 'application/json', '.png': 'image/png' };
let publicDir = '';
const posts = [];
const server = http.createServer((req, res) => {
  const path = decodeURIComponent(new URL(req.url, 'http://127.0.0.1').pathname);
  if (req.method !== 'GET' && req.method !== 'HEAD') posts.push(`${req.method} ${path}`);
  const file = join(publicDir, path === '/' ? 'index.html' : path.slice(1));
  if (path.startsWith('/api/') || !existsSync(file)) { res.writeHead(404); res.end(); return; }
  res.writeHead(200, { 'Content-Type': MIME[extname(file)] ?? 'application/octet-stream' });
  res.end(readFileSync(file));
});
await new Promise((done) => server.listen(0, '127.0.0.1', done));
const base = `http://127.0.0.1:${server.address().port}`;

const profile = mkdtempSync(join(tmpdir(), 'spinlab-brief-chrome-'));
const chrome = spawn(chromePath, ['--headless=new', '--disable-gpu', '--no-first-run', '--no-default-browser-check',
  '--disable-background-networking', '--remote-debugging-port=0', `--user-data-dir=${profile}`, 'about:blank'], { stdio: 'ignore' });
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));

let ws;
const pending = new Map();
const requested = [];
let nextId = 1;
const send = (method, params = {}, sessionId) => new Promise((done, fail) => {
  const id = nextId++;
  pending.set(id, { done, fail });
  ws.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
});

try {
  const portFile = join(profile, 'DevToolsActivePort');
  for (let i = 0; i < 100 && !existsSync(portFile); i += 1) await sleep(100);
  const port = readFileSync(portFile, 'utf8').split('\n')[0];
  const info = await (await fetch(`http://127.0.0.1:${port}/json/version`)).json();
  ws = new WebSocket(info.webSocketDebuggerUrl);
  await new Promise((done, fail) => { ws.onopen = done; ws.onerror = fail; });
  ws.onmessage = ({ data }) => {
    const msg = JSON.parse(data);
    if (msg.method === 'Network.requestWillBeSent') requested.push(msg.params.request.url);
    const waiting = msg.id && pending.get(msg.id);
    if (!waiting) return;
    pending.delete(msg.id);
    if (msg.error) waiting.fail(new Error(msg.error.message)); else waiting.done(msg.result);
  };

  for (const name of ['nochart', 'chart']) {
    const library = join(demo, name, 'library');
    publicDir = join(demo, name, 'public');
    const python = (script, ...args) => execFileSync('python3', [join(repo, 'scripts', script), ...args], { encoding: 'utf8' });
    python('export_static_library.py', '--library-root', library, '--output-dir', publicDir,
      '--rules-book-dir', join(repo, 'Sources/SpinLabApp/config'));
    python('validate_web_library.py', '--output-dir', publicDir);
    const preview = readFileSync(join(demo, name, 'preview.txt'), 'utf8');
    const fullPreview = readFileSync(join(demo, name, 'preview-full.txt'), 'utf8');
    assert.match(fullPreview, /to the Web Repository \S+\.\nVisibility: everyone who can open the Web Library site/,
      `${name}: the preview names the destination and who sees it`);
    assert.ok(fullPreview.endsWith(preview), `${name}: the preview shows the text to be saved`);

    const { targetId } = await send('Target.createTarget', { url: 'about:blank' });
    const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true });
    await send('Network.enable', {}, sessionId);
    await send('Network.setBypassServiceWorker', { bypass: true }, sessionId);
    await send('Emulation.setDeviceMetricsOverride', { ...VIEW, deviceScaleFactor: 2, mobile: true }, sessionId);
    const run = async (expression) => {
      const out = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }, sessionId);
      if (out.exceptionDetails) throw new Error(JSON.stringify(out.exceptionDetails));
      return out.result.value;
    };
    const capture = async (label) => {
      const shot = await send('Page.captureScreenshot', { format: 'png' }, sessionId);
      const png = Buffer.from(shot.data, 'base64');
      writeFileSync(join(captures, `${name}-${label}.png`), png);
      shots[`${name}-${label}.png`] = createHash('sha256').update(png).digest('hex');
    };
    await send('Page.navigate', { url: `${base}/index.html` }, sessionId);
    await sleep(1200);

    // Open the Sample the way a reader does: tap it in the list.
    await run(`(async () => {
      if (!document.querySelector('[data-sample-key]')) document.querySelector('[data-group]').click();
      await new Promise((r) => setTimeout(r, 200));
      document.querySelector('[data-sample-key]').click();
      await new Promise((r) => setTimeout(r, 500));
    })()`);
    await capture('1-after-tap');

    const page = await run(`(() => {
      const note = document.querySelector('.note-text');
      const images = [...document.querySelectorAll('.charts-panel img')];
      return {
        note: note?.textContent ?? '',
        noteTop: note ? note.getBoundingClientRect().top + window.scrollY : -1,
        chartsTop: document.querySelector('.charts-panel').getBoundingClientRect().top + window.scrollY,
        images: images.length, loaded: images.filter((i) => i.complete && i.naturalWidth > 0).length,
        overflow: document.documentElement.scrollWidth - window.innerWidth,
        height: document.documentElement.scrollHeight,
      };
    })()`);
    assert.ok(page.note.startsWith(preview), `${name}: the published note starts with the previewed finding`);
    assert.ok(page.note.indexOf('Judgment:') < page.note.indexOf('Limits:'), `${name}: judgment first`);
    assert.ok(page.note.indexOf('Limits:') < page.note.indexOf('Measured:'), `${name}: limits before numbers`);
    assert.ok(page.note.includes('not confirmed by the researcher') && page.note.includes('Older hand note'));
    assert.ok(page.overflow <= 0, `${name}: page is wider than the phone by ${page.overflow}px`);
    assert.equal(page.images, name === 'chart' ? 1 : 0, `${name}: chart count`);
    assert.ok(page.noteTop < page.chartsTop, `${name}: the finding comes before the charts`);

    await run(`document.querySelector('.note-section').scrollIntoView()`);
    await sleep(300);
    await capture('2-finding');
    if (name === 'chart') {
      await run(`document.querySelector('.charts-panel img').scrollIntoView({ block: 'center' })`);
      await sleep(500);
      assert.equal(await run(`[...document.querySelectorAll('.charts-panel img')].filter((i) => i.naturalWidth > 0).length`), 1, 'chart loads');
      await capture('3-chart');
    }

    // Edit, then Cancel: nothing is queued or sent and the note is as before.
    const after = await run(`(async () => {
      document.querySelector('[data-note-action="edit"]').click();
      await new Promise((r) => setTimeout(r, 200));
      const editor = document.querySelector('[data-note-editor]');
      editor.value = 'discarded edit';
      editor.dispatchEvent(new Event('input', { bubbles: true }));
      document.querySelector('[data-note-action="cancel"]').click();
      await new Promise((r) => setTimeout(r, 300));
      return { note: document.querySelector('.note-text').textContent, queued: document.querySelectorAll('[data-note-op-id]').length };
    })()`);
    assert.deepEqual(after, { note: page.note, queued: 0 }, `${name}: cancel changes nothing`);
    // A Sample without a note keeps the usual phone order: charts, then details.
    const unnoted = await run(`(async () => {
      document.querySelectorAll('[data-sample-key]')[1].click();
      await new Promise((r) => setTimeout(r, 400));
      const top = (s) => document.querySelector(s).getBoundingClientRect().top;
      return { noted: !!document.querySelector('[data-noted]'), chartsFirst: top('.charts-panel') < top('.metadata-panel') };
    })()`);
    assert.deepEqual(unnoted, { noted: false, chartsFirst: true }, `${name}: unnoted Sample layout`);
    // Compare mode keeps its own order, charts first, even on a noted Sample.
    const compare = await run(`(async () => {
      document.querySelectorAll('[data-sample-key]')[0].click();
      await new Promise((r) => setTimeout(r, 300));
      [...document.querySelectorAll('button')].find((b) => b.textContent.trim() === 'Compare').click();
      await new Promise((r) => setTimeout(r, 500));
      const top = (s) => document.querySelector(s).getBoundingClientRect().top;
      return { overview: !!document.querySelector('.compare-overview'), chartsFirst: top('.charts-panel') < top('.metadata-panel') };
    })()`);
    assert.deepEqual(compare, { overview: true, chartsFirst: true }, `${name}: Compare layout`);
    console.log(`PASS ${name}: viewport ${VIEW.width}x${VIEW.height}, note at ${Math.round(page.noteTop)}px of ${page.height}px, ${page.images} chart(s)`);
    await send('Target.closeTarget', { targetId });
  }

  const outside = requested.filter((url) => !url.startsWith(base) && !/^(data|about|blob):/.test(url));
  assert.deepEqual(outside, [], 'no request left this machine');
  assert.deepEqual(posts, [], 'nothing was posted');
  const head = execFileSync('git', ['-C', repo, 'rev-parse', 'HEAD'], { encoding: 'utf8' }).trim();
  writeFileSync(join(captures, 'manifest.json'), JSON.stringify({ head, viewport: VIEW, captures: shots }, null, 2));
  console.log(`MOBILE_RESEARCH_BRIEF_PASS head=${head} captures=${captures}`);
} finally {
  ws?.close();
  chrome.kill('SIGKILL');
  server.close();
  await sleep(300);
  rmSync(profile, { recursive: true, force: true });
}
