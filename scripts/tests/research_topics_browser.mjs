// #666 part C: the research topic pages in real headless Chrome, at phone (390x844) and computer (1440x900) size.
//   node scripts/tests/research_topics_browser.mjs <site dir> <captures dir>
// <site dir> is an exported Web Library public/ folder that also holds the synthetic research/ fixture
// (scripts/tests/research_topics_fixture.py). Nothing leaves this machine; screenshots go to <captures dir>.
import assert from 'node:assert/strict';
import http from 'node:http';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { cpus, loadavg, tmpdir } from 'node:os';
import { extname, join, resolve } from 'node:path';
import { startChrome } from '../start_chrome.mjs';

const site = resolve(process.argv[2] ?? '');
const captures = resolve(process.argv[3] ?? '');
assert.ok(process.argv[2] && existsSync(join(site, 'topics.html')), 'usage: research_topics_browser.mjs <site dir> <captures dir>');
mkdirSync(captures, { recursive: true });
const chromePath = process.env.SPINLAB_CHROME ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const SIZES = { phone: { width: 390, height: 844, mobile: true, scale: 2 }, desktop: { width: 1440, height: 900, mobile: false, scale: 1 } };
const A = 'top_harmonic_ahe';
const B = 'top_hc_vs_t';

const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'application/javascript', '.css': 'text/css', '.json': 'application/json', '.png': 'image/png' };
const requested = [];
// Paths whose answer is cut off halfway: a number is how many times, so a retry gets through; Infinity never does.
// Halfway, because Chrome itself repeats a request that got no answer at all, but only on a reused connection.
const cut = new Map();
let lateScript = null; // a script path answered late, as on a slow connection
let planSaved = false; // SpinLab has saved the edit of the Research Plan
const server = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://127.0.0.1');
  let path = decodeURIComponent(url.pathname);
  if (path.startsWith('/plan/')) {
    path = path.slice('/plan'.length);
    const reply = (value) => {
      res.writeHead(200, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
      res.end(JSON.stringify(value));
    };
    if (path === '/data/library.json') return reply({ layoutVersion: 2, libraryId: 'test-plan', samples: [] });
    if (path === '/api/research-plan') return reply(req.method === 'POST'
      ? { markdown: '# Suggested <img src=x>' }
      : planSaved ? { revision: 2, markdown: '# Suggested <img src=x>', canDraft: true }
      : { revision: 1, markdown: '# Original', canDraft: true });
    if (path === '/api/ops') return reply({ status: 'accepted' });
    if (path === '/api/ops/status') return reply({ operations: planSaved
      ? url.searchParams.get('ids').split(',').map((id) => ({ operation_id: id, status: 'applied', receipt: null })) : [] });
  }
  // Exercise the deployed routes as well as an ordinary static server.
  if (path.startsWith('/pages/')) {
    path = path.slice('/pages'.length);
    if (/^\/(index|news|topics|new-sample)\.html$/.test(path)) {
      const target = path === '/index.html' ? '/' : path.slice(0, -5);
      res.writeHead(301, { Location: '/pages' + target + url.search });
      res.end();
      return;
    }
    if (path === '/news' || path === '/topics' || path === '/new-sample') path += '.html';
  }
  const file = join(site, path === '/' ? 'index.html' : path.slice(1));
  if (path.startsWith('/api/') || !existsSync(file) || !file.startsWith(site)) { res.writeHead(404); res.end(); return; }
  const cuts = cut.get(path) ?? 0;
  if (cuts > 0) {
    cut.set(path, cuts - 1);
    const body = readFileSync(file);
    res.writeHead(200, { 'Content-Type': 'application/json', 'Content-Length': body.length, 'Cache-Control': 'no-store' });
    res.write(body.subarray(0, body.length >> 1), () => req.socket.destroy());
    return;
  }
  setTimeout(() => {
    res.writeHead(200, { 'Content-Type': MIME[extname(file)] ?? 'application/octet-stream', 'Cache-Control': 'no-store' });
    res.end(readFileSync(file));
  }, path === lateScript ? 1500 : 0);
});
await new Promise((done) => server.listen(0, '127.0.0.1', done));
const base = `http://127.0.0.1:${server.address().port}`;
const profile = mkdtempSync(join(tmpdir(), 'spinlab-research-chrome-'));
const { chrome, wsUrl, output } = await startChrome(chromePath, profile);
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
// A wait that ran out says how busy the Mac was: on an overloaded one it tells nothing about the page.
const load = () => `load average ${loadavg()[0].toFixed(0)} on ${cpus().length} cores`;

let ws;
const pending = new Map();
let nextId = 1;
// Without this, a Chrome that quit looks like a page that does not answer.
let gone = null;
const lost = (reason) => {
  gone ??= new Error(reason);
  for (const waiting of pending.values()) waiting.fail(gone);
  pending.clear();
};
// `exit`, not `close`: a helper that still holds stderr delays `close`.
chrome.on('exit', (code, signal) => lost(`Chrome exited (code ${code}, signal ${signal}${code === 0 ? '; something asked it to quit, on a Mac see "Chrome in the page tests" in TESTING_STRATEGY.md' : ''}). Its output:\n${output()}\nwhile running`));
const send = (method, params = {}, sessionId) => new Promise((done, fail) => {
  if (gone) { fail(gone); return; }
  const id = nextId++;
  const timer = setTimeout(() => { pending.delete(id); fail(new Error(`${method} was not answered in time (${load()})`)); }, 20000);
  pending.set(id, { done: (v) => { clearTimeout(timer); done(v); }, fail: (e) => { clearTimeout(timer); fail(e); } });
  ws.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
});

// The limit only ends a wait that will never succeed; it is long because this Mac may be compiling at the same time.
async function until(fn, what, ms = 30000) {
  const end = Date.now() + ms;
  let last;
  while (Date.now() < end) {
    // A page that is navigating leaves Runtime.evaluate unanswered or refuses it: that is "not yet", not a failure.
    try { last = await fn(); } catch (error) { if (!/not answered in time|Inspected target navigated|Execution context was destroyed/.test(String(error))) throw error; last = false; }
    if (last) return last;
    await sleep(60);
  }
  throw new Error(`timed out waiting for ${what} (${load()})`);
}

const results = [];
try {
  ws = new WebSocket(wsUrl);
  await new Promise((done, fail) => { ws.onopen = done; ws.onerror = fail; });
  // The connection closes just before the exit is known: give the exit, which says more, a moment to arrive.
  ws.onclose = ({ code }) => setTimeout(() => lost(`the connection to Chrome closed (code ${code}) but Chrome is still running`), 2000).unref();
  ws.onmessage = ({ data }) => {
    const msg = JSON.parse(data);
    if (msg.method === 'Network.requestWillBeSent') requested.push(msg.params.request.url);
    const waiting = msg.id && pending.get(msg.id);
    if (!waiting) return;
    pending.delete(msg.id);
    if (msg.error) waiting.fail(new Error(msg.error.message)); else waiting.done(msg.result);
  };

  for (const [sizeName, size] of Object.entries(SIZES).filter(([name]) => !process.env.RESEARCH_SIZE || name === process.env.RESEARCH_SIZE)) {
    await send('Storage.clearDataForOrigin', { origin: new URL(base).origin, storageTypes: 'all' }).catch(() => {});
    const { targetId } = await send('Target.createTarget', { url: 'about:blank' });
    const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true });
    await send('Network.enable', {}, sessionId);
    await send('Network.setBypassServiceWorker', { bypass: true }, sessionId);
    await send('Emulation.setDeviceMetricsOverride', { width: size.width, height: size.height, deviceScaleFactor: size.scale, mobile: size.mobile }, sessionId);
    const run = async (expression) => {
      let out;
      for (let attempt = 0; ; attempt += 1) {
        try { out = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }, sessionId); break; } catch (error) {
          if (attempt >= 3 || !/not answered in time/.test(String(error))) throw new Error(`${error.message}: ${expression.slice(0, 120)}`);
          await sleep(500); // the page was navigating
        }
      }
      if (out.exceptionDetails) throw new Error(JSON.stringify(out.exceptionDetails));
      return out.result.value;
    };
    // Leaving the page is never part of an evaluated answer: the answer would be lost with the page, and run() would leave twice.
    const goBack = () => run(`setTimeout(() => history.back(), 50) && true`);
    const reload = async () => {
      await run(`window.__beforeReload = true`);
      await send('Page.reload', {}, sessionId);
      await until(() => run(`window.__beforeReload === undefined`), 'the reloaded page');
    };
    const shot = async (label) => {
      const image = await send('Page.captureScreenshot', { format: 'png' }, sessionId);
      writeFileSync(join(captures, `${sizeName}-${label}.png`), Buffer.from(image.data, 'base64'));
    };
    // The whole element, also the part below the fold (a stacked comparison is taller than a phone screen).
    const shotOf = async (label, selector) => {
      const box = await run(`(() => { const r = document.querySelector(${JSON.stringify(selector)}).getBoundingClientRect(); return { x: r.left + scrollX, y: r.top + scrollY, width: r.width, height: r.height }; })()`);
      const image = await send('Page.captureScreenshot', { format: 'png', captureBeyondViewport: true, clip: { ...box, scale: 1 } }, sessionId);
      writeFileSync(join(captures, `${sizeName}-${label}.png`), Buffer.from(image.data, 'base64'));
    };
    let opened = [];
    const open = async (query, dir = '') => {
      const mark = requested.length;
      await send('Page.navigate', { url: `${base}${dir}/topics.html${query}` }, sessionId);
      await until(async () => (await run(`document.getElementById('topics-root')?.dataset.state`)) && (await run(`document.getElementById('topics-root').dataset.state`)) !== 'loading', `page ${query}`);
      await sleep(250);
      opened = requested.slice(mark);
    };
    const quality = async (label) => {
      const floor = sizeName === 'desktop' ? 14 : 12;
      const q = await run(`(() => {
        const small = [];
        for (const el of document.querySelectorAll('#topics-root *, .site-nav *')) {
          const own = [...el.childNodes].some((n) => n.nodeType === 3 && n.textContent.trim());
          if (!own || !el.getClientRects().length) continue;
          const px = parseFloat(getComputedStyle(el).fontSize);
          if (px < ${floor}) small.push(el.tagName + ':' + el.textContent.trim().slice(0, 30) + ':' + px);
        }
        return { overflow: document.documentElement.scrollWidth - window.innerWidth, small, errors: document.querySelectorAll('.rs-error').length };
      })()`);
      assert.ok(q.overflow <= 0, `${sizeName} ${label}: page is ${q.overflow}px wider than the screen`);
      assert.deepEqual(q.small, [], `${sizeName} ${label}: text under ${floor}px`);
      return q;
    };
    const text = (selector) => run(`document.querySelector(${JSON.stringify(selector)})?.innerText ?? ''`);

    // One selected section must agree with the actual rendered destination after redirects.
    await open('', '/pages');
    const active = async (label) => assert.deepEqual(
      await run(`Array.from(document.querySelectorAll('.site-nav [aria-current="page"]'), a => a.innerText)`),
      [label], `${sizeName}: current section after Pages redirect`);
    await active('News');
    assert.deepEqual(await run(`Array.from(document.querySelectorAll('.site-nav a'), a => a.innerText)`), ['News', 'Research', 'Library'], `${sizeName}: top nav has exactly 3 sections`);
    const follow = async (label, selector) => {
      await run(`Array.from(document.querySelectorAll('.site-nav a')).find(a => a.innerText === ${JSON.stringify(label)}).click()`);
      await until(async () => await run(`!!document.querySelector(${JSON.stringify(selector)}) && document.readyState === 'complete'`), label);
      await active(label);
    };
    await follow('Research', '.rs-cards:not(.rs-news-list) > li');
    await follow('Library', '#ov-count:not(:empty)');
    assert.ok(await run(`document.querySelectorAll('.ov-card').length === 6 && !location.search.includes('sample=')`));
    await send('Page.navigate', { url: `${base}/pages/new-sample.html` }, sessionId);
    await until(async () => await run(`!!document.querySelector('.new-sample-back') && document.readyState === 'complete'`), 'New sample');
    await follow('News', '.rs-news-list > li');
    await run(`document.querySelector('.rs-news-list h3 a').click()`);
    await until(async () => await run(`!!document.querySelector('#cl-h')`), 'News report');
    await active('News');
    // Unified light color scheme even when OS prefers dark mode
    await send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: 'dark' }] }, sessionId);
    for (const checkPath of ['/news.html', '/topics.html?view=research', '/index.html?view=library', '/new-sample.html', '/growth.html']) {
      await send('Page.navigate', { url: `${base}${checkPath}` }, sessionId);
      await until(async () => (await run(`document.readyState`)) === 'complete', checkPath);
      const scheme = await run(`({ meta: document.querySelector('meta[name="color-scheme"]')?.content || '', rootScheme: getComputedStyle(document.documentElement).colorScheme })`);
      assert.equal(scheme.meta, 'light', `${sizeName} ${checkPath}: meta color-scheme must be light`);
      assert.doesNotMatch(scheme.rootScheme, /dark/, `${sizeName} ${checkPath}: computed color-scheme must stay light`);
      if (checkPath === '/growth.html') {
        assert.equal(await run(`!!document.querySelector('.site-nav')`), true, `${sizeName} /growth.html: must load unified site-nav`);
      }
    }
    await send('Emulation.setEmulatedMedia', { features: [] }, sessionId);
    await run(`localStorage.clear()`);

    // A suggestion is inert Markdown. Only explicit confirmation creates one outbox item.
    await open('?view=research', '/plan');
    await run(`document.querySelector('.rs-plan-open').click()`);
    await until(() => run(`document.querySelector('[data-editor]')?.value === '# Original'`), 'read plan');
    await run(`document.querySelector('[data-ai]').open = true;
      document.querySelector('[data-request]').value = 'Compare directions';
      document.querySelector('[data-ask]').click()`);
    await until(() => run(`!document.querySelector('[data-review]').hidden`), 'plan suggestion');
    assert.equal(await run(`document.querySelector('[data-editor]').value`), '# Original');
    assert.equal(await run(`document.querySelectorAll('.rs-plan img').length`), 0);
    assert.equal(await run(`SpinLabMobileStore.listOutbox().then(items => items.length)`), 0);
    await run(`document.querySelector('[data-use]').click(); document.querySelector('[data-save]').click()`);
    await until(() => run(`document.querySelector('.rs-plan [role=status]').textContent.includes('Waiting for SpinLab')`), 'confirmed plan');
    assert.deepEqual(await run(`SpinLabMobileStore.listOutbox().then(items => items.map(i =>
      [i.kind, i.target_library_id, i.baseline.revision, i.payload.markdown, i.status]))`),
      [['researchPlanSet', 'test-plan', '1', '# Suggested <img src=x>', 'accepted']]);
    // Nobody presses Check status: the open window finds the saved edit itself.
    planSaved = true;
    await until(() => run(`document.querySelector('.rs-plan [role=status]').textContent === 'Saved in SpinLab · v2'`), 'saved plan without a press');
    assert.equal(await run(`document.querySelector('[data-editor]').readOnly`), false);
    planSaved = false;
    await run(`SpinLabMobileStore.listOutbox().then(([item]) => SpinLabMobileStore.removeOutboxRecord(item.operation_id))`);
    await run(`document.querySelector('[data-close]').click()`);

    // A new device joins every measured panel automatically, without a pair picker.
    await open('?topic=' + A + '&update=upd_a1_first_ten', '/harmonics');
    await active('News');
    const report = await run(`(() => {
      const card = document.querySelector('.hr-selected');
      const angles = node => [...node.querySelectorAll('path[data-device]')].map(line => line.dataset.device);
      return [card.querySelectorAll('figure').length, angles(card.querySelector('figure')),
        card.querySelectorAll('.hr-empty').length, card.querySelector('.hr-legend').innerText,
        document.querySelectorAll('.hr-rank[data-sample]').length, document.querySelector('.hr-table').innerText];
    })()`);
    assert.deepEqual(report.slice(0, 3), [9, ['0deg', '30deg', '60deg'], 2]);
    assert.match(report[3], /60°/);
    assert.equal(report[4], 2);
    assert.match(report[5], /—/);
    assert.match(report[5], /N\/A/);
    assert.match(await text('.hr-selected'), /1ω mismatch vs 0° at 60° \(r = -0\.980, difference 8\.2%\), not ranked/, 'a failed check says why');
    assert.deepEqual(await run(`[...document.querySelectorAll('.hr-table [data-sort]')].map(b => b.innerText.replace(/ ↑/, ''))`),
      ['90 K', '70 K', '30 K'], 'temperatures measured within the tolerance are one column');
    const at90 = await run(`[...document.querySelectorAll('.hr-rank[data-sample]')].map(r => r.querySelectorAll(':scope > span')[0].innerText)`);
    assert.deepEqual(at90, ['N/A', 'N/A'], 'a passing 1ω check alone gives no 3ω number');
    const selected = await text('.hr-selected');
    assert.match(selected, /No usable 3ω X signal for 60°/);
    assert.match(selected, /Several figures at these conditions, see Standard plots/);
    assert.match(selected, /No loop of 60° at these conditions/);
    assert.match(selected, /10 K · 3ω: only 0° measured, see Standard plots/, 'a device measured alone is named');
    await run(`document.querySelector('[data-metric="2"]').click()`);
    assert.match(await text('.hr-table'), /-0.980/);
    await run(`document.querySelector('[data-zoom]').click()`);
    assert.equal(await run(`document.querySelectorAll('dialog[open] path[data-device]').length`), 3);
    await run(`document.querySelector('dialog[open]').close(); document.querySelector('[data-si]').click()`);
    assert.equal(await run(`document.querySelectorAll('.hr-si[open] figure').length`), 9);
    assert.equal((await quality('harmonic report')).errors, 0);
    if (sizeName !== 'phone') {
      const [below, clipped] = await run(`(() => {
        const copy = document.querySelector('.rs-copy').getBoundingClientRect(), report = document.querySelector('div.hr-report').getBoundingClientRect();
        const scroll = document.querySelector('.hr-scroll');
        return [report.top >= copy.bottom && report.left <= copy.left + 1, scroll.scrollWidth - scroll.clientWidth];
      })()`);
      assert.ok(below, 'the ranking and the curves use the full width under the text');
      assert.ok(clipped <= 0, `the ranking is cut off by ${clipped}px`);
    }
    // A curve file that does not arrive is not a measurement that is missing.
    const curves = `/harmonics/research/${A}/updates/upd_a1_first_ten/figures/`;
    cut.set(curves + 'fig_90_1.json', 2);
    cut.set(curves + 'fig_70_3.json', Infinity);
    await open('?topic=' + A + '&update=upd_a1_first_ten', '/harmonics');
    cut.clear();
    const lost = await run(`[...document.querySelectorAll('.hr-selected .hr-empty')].map(p => p.innerText)`);
    assert.deepEqual(lost, ['Several figures at these conditions, see Standard plots', 'Could not load', 'Unavailable'], 'a retried file is drawn, a lost one is not called missing');
    assert.match(await text('.hr-selected'), /Some curves could not be loaded; reload the page/);
    assert.match(await text('.hr-table'), /Not loaded/);

    // Another Sample measured at a nearby temperature never splits a Sample's own harmonics into two rows (#795),
    // in a report that records Workbench's conditions and in one saved before it did.
    for (const [site, limits, expected] of [
      ['/harmonics-two', /r ≥ 0\.98 and offset-corrected RMS mismatch ≤ 4%/, ['+750.000', '+750.000']],
      ['/harmonics-before', /does not record the limits/, ['+749.999', '+749.999']],
    ]) {
      await open('?topic=' + A + '&update=upd_a1_first_ten', site);
      assert.deepEqual(await run(`[...document.querySelectorAll('.hr-table [data-sort]')].map(b => b.innerText.replace(/ ↑/, ''))`), ['69.8 K'], site + ': one column');
      const values = await run(`[...document.querySelectorAll('.hr-rank[data-sample]')].map(r => r.querySelector(':scope > span').innerText.trim())`);
      assert.deepEqual(values, expected, site + ': both Samples are ranked');
      const rowsOf = async (i) => {
        await run(`document.querySelector('.hr-rank[data-sample="${i}"]').click()`);
        return run(`[...document.querySelectorAll('.hr-selected .hr-temp')].map(e => e.querySelector('strong').innerText + e.querySelector('small').innerText)`);
      };
      assert.deepEqual(await rowsOf(0), ['70 K'], site + ': one row, no "No 1ω check"');
      assert.deepEqual(await rowsOf(1), ['69.5 K'], site);
      assert.match(await run(`document.querySelector('.hr-report details').textContent`), limits, site);
    }

    // 1. recent updates
    await open('');
    assert.equal(await run(`document.getElementById('topics-root').dataset.state`), 'ready');
    const recent = await run(`({ cards: document.querySelectorAll('.rs-news-list > li').length, badge: !!document.querySelector('.rs-badge'), readReport: /Read report/i.test(document.body.innerText), first: document.querySelector('.rs-news-list h3').innerText })`);
    assert.equal(recent.cards, 5, "five updates across two topics");
    assert.equal(recent.badge, false, "News page has no AI draft badge");
    assert.equal(recent.readReport, false, "News page has no Read report button");
    assert.deepEqual(await run(`Research.readingCopy({title:'1ω, 2ω and 3ω',summary:'The two loops differ by 0.25 mΩ. Repeat the measurement.'})`),
      {headline:'The two loops differ by 0.25 mΩ.', body:'Repeat the measurement.', original:'1ω, 2ω and 3ω'});
    const choices = await run(`(() => {
      const plots = [1, 2, 3].flatMap(h => [20, 50].map(t => ({ id: h + '-' + t, image: 'f.png', featured: true, temperatureK: t })));
      const data = { id: 'u', figures: plots, summary: 'At 50 K the loops differ.',
        synthesis: { known: [{ updateID: 'u', claimID: 'c' }] }, claims: [{ id: 'c', evidence: ['e'] }],
        evidence: [{ id: 'e', figures: ['3-20', '3-50'] }] };
      const pick = () => Research.leadFigure(data)?.id;
      const linked = pick();
      data.summary = 'Compare 20 K and 50 K.';
      const ambiguous = pick();
      plots.forEach(f => { f.featured = f.id === '2-20'; });
      const explicit = pick();
      plots[2].image = '../unsafe.png';
      return [linked, ambiguous, explicit, pick() ?? null];
    })()`);
    assert.deepEqual(choices, ['3-50', '3-20', '2-20', null], 'use cited figures, respect the sole featured choice and reject unsafe paths');
    const pairs = await run(`(() => {
      const conditions = { currentRmsA: .002, frequencyHz: 17 };
      const dims = { sampleUID: 'a', temperatureK: 50, harmonic: 3 };
      const datasets = [{ id: 'd0', revision: 1 }, { id: 'd45', revision: 1 }];
      const f = { ...dims, kind: 'loopOverlay', image: 'f.png', id: 'f', unit: 'μΩ', devices: ['0deg', '45deg'], conditions, view: 'processed', datasets };
      const read = (change) => {
        const evidence = f.devices.map((device, i) => ({ ...dims, ...conditions, device, method: 'HFE', datasets: [datasets[i]],
          figures: ['f'], quantity: 'R_AHE', unit: 'Ω', value: (i + 1) / 1000 }));
        change(evidence);
        const update = { id: 'u', data: { figures: [f], evidence } };
        const div = document.createElement('div');
        Research.mountFigures(div, { topicId: 't', updates: [update] }, update);
        return [[...div.querySelectorAll('.rs-values strong')].map(e => e.textContent), div.querySelector('.rs-number-source')?.textContent ?? ''];
      };
      const computed = { signal: '3ω X', algorithm: 1 };
      return {
        entered: read(() => {}),
        rounded: read(e => { e[0].temperatureK = 50.1; e[1].currentRmsA = .00201; }),
        otherFrequency: read(e => { e[0].frequencyHz = 18; }),
        otherTemperature: read(e => { e[0].temperatureK = 51; }),
        // Two sweeps SpinLab measured at slightly different conditions, neither of them the figure's own mean.
        computed: read(e => { Object.assign(e[0], { computed, temperatureK: 50.0012, currentRmsA: .0020004 }); Object.assign(e[1], { computed, temperatureK: 50.0031, currentRmsA: .0019993 }); }),
        mixed: read(e => { e[0].computed = computed; }),
        otherDataset: read(e => { e[1].computed = computed; e[1].datasets = [{ id: 'elsewhere', revision: 1 }]; }),
        twice: read(e => { e.push(e[0]); }),
      };
    })()`);
    const both = ['1000 μΩ', '2000 μΩ'], agent = 'Entered by the agent, not verified', spinlab = 'Computed by SpinLab · algorithm 1 · signal 3ω X';
    assert.deepEqual(pairs, {
      entered: [both, agent], rounded: [both, agent], otherFrequency: [[], ''], otherTemperature: [[], ''],
      computed: [both, spinlab], mixed: [both, `0°: ${spinlab} · 45°: ${agent}`], otherDataset: [[], ''], twice: [[], ''],
    }, 'a paired readout says who the numbers are from, and there is none for mismatched or duplicate evidence');
    assert.match(recent.first, /Hc unit corrected/, 'newest update first');
    await quality('recent');
    await shot('1-recent');

    // 2. topic home: 3-tab minimalist layout (Summary default, Analyses, Figures on demand)
    await open(`?topic=${A}`);
    const summaryView = await run(`({
      tabs: [...document.querySelectorAll('.rs-topic-tab')].map((b) => [b.dataset.tab, b.innerText, b.getAttribute('aria-selected')]),
      activePanel: [...document.querySelectorAll('.rs-tab-panel')].filter((p) => !p.hidden).map((p) => p.dataset.panel),
      first: document.querySelector('#now-h')?.innerText,
      badge: document.querySelector('.rs-draftline')?.innerText,
      heroCount: document.querySelectorAll('.rs-hero-fig').length,
      coverageMountedBeforeTab: !!document.querySelector('#rs-coverage'),
      hasOpen: !!document.querySelector('[data-panel="summary"] [data-section="open"]'),
      hasNext: !!document.querySelector('[data-panel="summary"] [data-section="next"]'),
      uiChromeText: [
        ...document.querySelectorAll('.site-nav, .rs-topic-tabs, #rs-analysis-filters, .rs-prov, .rs-eyebrow'),
      ].map((el) => el.textContent).join(' '),
    })`);
    assert.deepEqual(summaryView.tabs, [['summary', 'Summary', 'true'], ['analyses', 'Analyses', 'false'], ['figures', 'Figures', 'false']]);
    assert.deepEqual(summaryView.activePanel, ['summary']);
    assert.equal(summaryView.first, 'Current judgement');
    assert.match(summaryView.badge, /AI draft · not adopted/);
    assert.ok(summaryView.heroCount <= 1, 'at most 1 inline featured figure on Summary');
    assert.equal(summaryView.coverageMountedBeforeTab, false, 'Figures coverage table is mounted on demand');
    assert.equal(summaryView.hasOpen, true, 'Open block merges uncertain/limits');
    assert.equal(summaryView.hasNext, true, 'Next checklist shown when present');
    assert.doesNotMatch(summaryView.uiChromeText, /[\u4e00-\u9fff]/, 'site UI chrome must be 100% English');
    await quality('topic home summary');
    await shot('2-topic-home');
    // Analyses tab: English tool filters, SpinLab Computed vs AI Analysis provenance, collapsed History & corrections
    await run(`document.querySelector('.rs-topic-tab[data-tab="analyses"]').click()`);
    const analysesView = await run(`({
      activePanel: [...document.querySelectorAll('.rs-tab-panel')].filter((p) => !p.hidden).map((p) => p.dataset.panel),
      filters: [...document.querySelectorAll('#rs-analysis-filters [data-filter]')].map((b) => b.innerText),
      historyOpen: document.querySelector('.rs-history-disclosure')?.open,
      historySummary: document.querySelector('.rs-history-disclosure > summary')?.innerText,
      aiBadges: document.querySelectorAll('[data-section="history"] .rs-prov-ai').length,
      spinlabBadges: document.querySelectorAll('[data-panel="analyses"] .rs-prov-spinlab').length,
    })`);
    assert.deepEqual(analysesView.activePanel, ['analyses']);
    assert.deepEqual(analysesView.filters, ['All', 'Screening', 'Compare', 'Symmetry', 'History']);
    assert.equal(analysesView.historyOpen, false, 'History & corrections starts collapsed');
    assert.match(analysesView.historySummary, /History & corrections/);
    assert.ok(analysesView.aiBadges >= 1, 'History updates carry AI Analysis badge');
    assert.ok(analysesView.spinlabBadges >= 1, 'Tool sections carry SpinLab Computed badge');
    const symmetry = await run(`(() => { const x = document.querySelector('[data-section="tool-symmetry"]'); return { hidden: x.hidden, text: x.innerText, ids: [...x.querySelectorAll('.rs-tool')].map((r) => r.dataset.tool) }; })()`);
    assert.deepEqual([symmetry.hidden, symmetry.ids], [false, ['sym-1a2b3c4d']], 'a published symmetry result stands in its section');
    assert.equal(await run(`document.querySelectorAll('[id^="tool-"]').length`), 0, 'only the page of an update has anchors for results');
    assert.match(symmetry.text, /SpinLab Computed[\s\S]*sym-1a2b3c4d[\s\S]*结论：3 重/);
    const compare = await run(`(() => { const x = document.querySelector('[data-section="tool-compare"]'); return { hidden: x.hidden, text: x.innerText, ids: [...x.querySelectorAll('.rs-tool')].map((r) => r.dataset.tool) }; })()`);
    assert.deepEqual([compare.hidden, compare.ids], [false, ['cmp-1a2b3c4d']], 'a published compare result stands in its section');
    assert.match(compare.text, /SpinLab Computed[\s\S]*cmp-1a2b3c4d[\s\S]*frontEnergy/);
    await run(`document.querySelector('#rs-analysis-filters [data-filter="history"]').click()`);
    assert.equal(await run(`document.querySelector('.rs-history-disclosure')?.open`), true, 'History filter opens History disclosure');
    await quality('topic home analyses');
    await shot('2b-topic-analyses');
    // Figures tab: lazy mount of viewer and full union coverage table
    await run(`document.querySelector('.rs-topic-tab[data-tab="figures"]').click()`);
    const home = await run(`({
      activePanel: [...document.querySelectorAll('.rs-tab-panel')].filter((p) => !p.hidden).map((p) => p.dataset.panel),
      figuresInPage: document.querySelectorAll('.rs-viewer img').length,
      tableRows: document.querySelectorAll('.rs-table tbody tr').length,
    })`);
    assert.deepEqual(home.activePanel, ['figures']);
    assert.ok(home.figuresInPage >= 1, 'the figure viewer shows a figure');
    // The topic home is the union over every readable update: Samples 1-20, 80 combinations, 88 entries (PN3 and PN5 twice).
    assert.equal(home.tableRows, 88, 'coverage lists every entry of every update: 40 (week 1) + 8 (re-measurement) + 40 (week 2)');
    const totals = await text('#rs-totals');
    assert.match(totals, /20 Samples and 80 combinations covered in 4 updates/);
    assert.match(totals, /PN11–PN20 and the PN7 current mismatch\) added 10 Samples and 40 combinations/);
    const union = await run(`(() => {
      const rows = [...document.querySelectorAll('#rs-coverage tbody tr')];
      const cell = (r, l) => r.querySelector('td[data-label="' + l + '"]');
      const names = new Set(rows.map((r) => cell(r, 'Sample').innerText.split(' ')[0]));
      return { samples: names.size, withUpdateLink: rows.filter((r) => cell(r, 'Update')?.querySelector('a[href*="update="]')).length,
        options: document.querySelectorAll('#rs-cov-sample option').length, images: document.querySelectorAll('#rs-viewer img').length,
        noImageLine: !document.getElementById('rs-imgcount') && !/Images requested/.test(document.body.innerText), hasPn1: names.has('PN1-a'), hasPn20: names.has('PN20-a') };
    })()`);
    assert.equal(union.samples, 20, 'the home lists Samples 1-20');
    assert.ok(union.hasPn1 && union.hasPn20);
    assert.equal(union.withUpdateLink, 88, 'every row names and links its update');
    assert.equal(union.options, 21, 'filter by Sample offers all 20 Samples');
    assert.equal(union.images, 1, 'only the shown figure is in the page');
    assert.ok(union.noImageLine, 'the reader-facing "Images requested now" line is gone');
    const pngs = () => opened.filter((url) => /\.png(\?|$)/.test(url)).length;
    assert.ok(pngs() <= 1, 'opening the topic home requests at most the one shown image (of 160+ figures)');
    await run(`document.querySelector('#rs-viewer').scrollIntoView()`);
    await until(async () => requested.slice(requested.length - 40).filter((url) => /\.png(\?|$)/.test(url)).length >= 1 || pngs() === 1, 'the shown image loads when scrolled to');
    // A combination present in several updates keeps every entry; a later failure never hides an earlier figure.
    await run(`(() => { const f = document.getElementById('rs-cov-sample'); f.value = 'smp_pn03'; f.dispatchEvent(new Event('change', { bubbles: true })); })()`);
    const pn3 = await run(`[...document.querySelectorAll('#rs-coverage tbody tr')].map((r) => r.innerText.split(String.fromCharCode(10)).join(' '))`);
    assert.equal(pn3.length, 8, 'PN3: 4 combinations in week 1 and 4 in the re-measurement');
    const pn3Both = pn3.filter((r) => /30 K.3ω/.test(r));
    assert.equal(pn3Both.length, 2, 'PN3 at 30 K third harmonic has two entries');
    assert.ok(pn3Both.some((r) => /4 mA rms/.test(r)) && pn3Both.some((r) => /2 mA rms/.test(r)), 'different current stays a separate entry');
    await run(`(() => { const f = document.getElementById('rs-cov-sample'); f.value = 'smp_pn05'; f.dispatchEvent(new Event('change', { bubbles: true })); })()`);
    const pn5 = await run(`[...document.querySelectorAll('#rs-coverage tbody tr')].map((r) => r.innerText.split(String.fromCharCode(10)).join(' ')).filter((r) => /60 K.1ω/.test(r))`);
    assert.equal(pn5.length, 2);
    assert.ok(pn5.some((r) => /Read failed/.test(r)) && pn5.some((r) => /Drawn/.test(r) && /Processed/.test(r)), 'drawn in week 1, read failure later: both kept');
    await run(`document.getElementById('totals-anchor')?.scrollIntoView() ?? document.getElementById('coverage').scrollIntoView()`);
    await shot('2c-union-filter');
    // The viewer keeps week 1's PN5 figure and says the later update failed; the Update control reaches both.
    await open(`?topic=${A}&k=loopOverlay&s=smp_pn05&t=60&h=1&d=30deg&v=processed`);
    assert.match(await run(`document.querySelector('#rs-viewer img').getAttribute('src')`), /upd_a1_first_ten/);
    assert.match(await text('#rs-viewer'), /PN3 and PN5 measured again: Read failed[\s\S]*truncated/);
    // The failed update is reachable from the Update control, which then explains the failure.
    assert.equal(await run(`document.querySelector('[data-dim="u"]').options.length`), 3, 'newest + the two updates that have this combination');
    await run(`(() => { const s = document.querySelector('[data-dim="u"]'); s.value = 'upd_r2_remeasure'; s.dispatchEvent(new Event('change', { bubbles: true })); })()`);
    assert.equal(await run(`document.querySelectorAll('#rs-viewer img').length`), 0);
    assert.match(await text('#rs-viewer'), /Read failed[\s\S]*truncated/);
    await run(`(() => { const s = document.querySelector('[data-dim="u"]'); s.value = ''; s.dispatchEvent(new Event('change', { bubbles: true })); })()`);
    assert.match(await run(`document.querySelector('#rs-viewer img').getAttribute('src')`), /upd_a1_first_ten/);
    await open(`?topic=${A}&k=loopOverlay&s=smp_pn03&t=30&h=3&d=30deg&v=processed&u=upd_r2_remeasure`);
    assert.match(await run(`document.querySelector('#rs-viewer img').getAttribute('src')`), /upd_r2_remeasure/);
    assert.equal(await run(`document.querySelector('[data-dim="u"]').options.length`), 3, 'newest + two updates that drew it');
    await run(`(() => { const s = document.querySelector('[data-dim="u"]'); s.value = 'upd_a1_first_ten'; s.dispatchEvent(new Event('change', { bubbles: true })); })()`);
    assert.match(await run(`document.querySelector('#rs-viewer img').getAttribute('src')`), /upd_a1_first_ten/);
    assert.match(await run(`location.search`), /u=upd_a1_first_ten/);
    await run(`document.querySelector('#rs-viewer').scrollIntoView()`);
    await shot('2d-union-update-choice');
    // An unreadable update is named, so the total is not mistaken for complete.
    if (existsSync(join(site, 'partial', 'topics.html'))) {
      await open(`?topic=${A}&tab=figures`, '/partial');
      assert.match(await text('#rs-totals ~ .rs-error'), /Not included: upd_r2_remeasure/);
    }
    await open(`?topic=${A}`);
    const homeText = await text('[data-panel="summary"]');
    assert.match(homeText, /Hc is about 12% lower/);
    assert.match(homeText, /Revised/);
    await quality('topic home');
    await shot('2b-topic-answer');

    // A claim that a later update revises or overturns is marked wherever it is shown, with a link to the revising claim.
    await open(`?topic=${A}&update=upd_a1_first_ten`);
    const revised = await run(`({ c1: !!document.querySelector('#claim-c1 .rs-revised'), c2: document.querySelector('#claim-c2 .rs-revised')?.innerText ?? '',
      c3: document.querySelector('#claim-c3 .rs-revised a')?.getAttribute('href') ?? '' })`);
    assert.equal(await run(`!!document.querySelector('#chg-h')`), false, 'the first report has no previous-change filler');
    const sources = await run(`[...document.querySelectorAll('.rs-evidence .rs-number-source')].map((x) => x.textContent)`);
    assert.ok(sources.length && sources.every((x) => x === 'Entered by the agent, not verified'), 'numbers from before SpinLab filled them say so');
    assert.equal(revised.c1, false, 'a claim nothing revises is not marked');
    assert.match(revised.c2, /Revised later[\s\S]*revised by/);
    assert.match(revised.c3, /update=upd_a2_next_ten#claim-c3/, 'the mark links to the overturning claim');
    await open(`?topic=${A}`);
    await shot('2c-revised-mark');

    // 3. update 2: counterexample, change against the earlier claim, revised and missing Datasets
    await open(`?topic=${A}&update=upd_a2_next_ten`);
    const upd = await run(`({ claims: document.querySelectorAll('.rs-claim').length, against: [...document.querySelectorAll('.rs-against')].map((x) => x.innerText),
      note: document.querySelector('.rs-note-warn')?.innerText ?? '', ownFigs: document.querySelectorAll('#rs-figures [data-fig]').length,
      libLinks: [...document.querySelectorAll('.rs-evidence a[href^="./index.html?sample="]')].length })`);
    assert.equal(upd.claims, 4);
    // SpinLab's calculation and the agent's text are marked apart, and each mark says whose it is.
    const origin = await run(`({ calculated: [...document.querySelectorAll('[data-section="tool-symmetry"]')].map((x) => x.innerText),
      compare: [...document.querySelectorAll('[data-section="tool-compare"]')].map((x) => x.innerText),
      ai: [...document.querySelectorAll('[data-provenance="ai"]')].map((x) => x.parentElement.textContent), values: document.querySelectorAll('.rs-tool tbody tr').length,
      mixed: document.querySelectorAll('.rs-tool [data-provenance="ai"], .rs-claim [data-provenance="spinlab"]').length })`);
    assert.equal(origin.calculated.length, 1);
    assert.match(origin.calculated[0], /SpinLab Computed[\s\S]*sym-1a2b3c4d[\s\S]*R_AHE HFE · harmonic 3 · temperature 30 K[\s\S]*结论：3 重/);
    assert.equal(origin.compare.length, 1);
    assert.match(origin.compare[0], /SpinLab Computed[\s\S]*cmp-1a2b3c4d[\s\S]*PN11-a[\s\S]*PN12-a[\s\S]*R_AHE HFE · by frontEnergy/);
    assert.ok(origin.ai.length === 2 && origin.ai.every((x) => /AI Analysis \S.* · 2026-12-12/.test(x)), JSON.stringify(origin.ai));
    assert.deepEqual([origin.values, origin.mixed], [14, 0]);
    assert.match(await run(`document.querySelector('#claim-c1 a[href$="#tool-sym-1a2b3c4d"]')?.closest('li').textContent ?? ''`), /SpinLab sym-1a2b3c4d 结论：3 重/, 'a claim cites the result');
    assert.deepEqual(await run(`[...document.querySelectorAll('[id^="tool-"], [id="symmetry-h"], [id="compare-h"]')].map((x) => x.id)`), ['compare-h', 'tool-cmp-1a2b3c4d', 'symmetry-h', 'tool-sym-1a2b3c4d'], 'one anchor for each result');
    await shot('3a-calculated');
    assert.equal(await run(`document.querySelectorAll('.rs-claim details.rs-scope:not([open])').length`), 4, 'conditions are secondary');
    assert.equal(await run(`document.querySelector('.rs-coverage').open`), false);
    await run(`document.querySelector('.rs-coverage summary').click()`);
    assert.ok(await run(`document.querySelector('#rs-coverage tbody tr').getClientRects().length`), 'full measurement list expands');
    assert.ok(upd.against.some((a) => /Overturns/.test(a)), 'the overturned claim is linked');
    assert.match(upd.note, /1 evidence item rests on Datasets that were revised/);
    await run(`document.querySelectorAll('.rs-claim details').forEach((d) => { d.open = true; })`);
    const evidence = await run(`({ revised: document.querySelectorAll('.rs-dataset-revised').length, flagged: document.querySelectorAll('.rs-evidence-flag').length,
      text: document.querySelector('#claim-c3').innerText })`);
    assert.ok(evidence.revised >= 1 && evidence.flagged >= 1, 'revised Dataset marked');
    assert.match(evidence.text, /Rescaling assumes linear response/);
    assert.match(evidence.text, /Entered by the agent, not verified/, 'a rescaled number says SpinLab did not compute it');
    const shownSources = await run(`[...document.querySelectorAll('.rs-evidence .rs-number-source')].map((x) => x.textContent)`);
    assert.ok(shownSources.some((x) => /^Computed by SpinLab · algorithm \d+ · signal 3ω X$/.test(x)), 'a number SpinLab computed says how');
    assert.match(evidence.text, /4 mA rms/, 'the 4 mA condition is visible on the evidence, in mA');
    assert.doesNotMatch(await text('#topics-root'), /\d A rms/, 'no current is shown in amperes');
    await quality('update page');
    await shot('3-update');
    await run(`document.querySelector('#claim-c3').scrollIntoView()`);
    await shot('3b-update-claim');
    // the week 2 page lists Samples 11-20 only; the re-measurement page lists PN3 and PN5 only
    const sampleSet = () => run(`[...new Set([...document.querySelectorAll('#rs-coverage tbody td[data-label="Sample"]')].map((c) => c.innerText.split(' ')[0]))].sort().join(',')`);
    assert.equal(await sampleSet(), Array.from({ length: 10 }, (_, i) => `PN${i + 11}-a`).sort().join(','), 'week 2 page: Samples 11-20 only');
    await open(`?topic=${A}&update=upd_r2_remeasure`);
    await run(`document.querySelector('.rs-coverage summary').click()`);
    assert.equal(await sampleSet(), 'PN3-a,PN5-a');
    // the first update names no figure of the second update
    await open(`?topic=${A}&update=upd_a1_first_ten`);
    assert.ok((await run(`document.querySelectorAll('#rs-figures [data-fig]').length`)) > 0);
    assert.ok(!(await run(`document.querySelector('#rs-figures').innerHTML.includes('fig_a2_')`)), 'only its own figures');
    assert.match(await text('.rs-note-warn') + await text('#topics-root'), /missing|revised/, 'status shown');

    // 4. switching, zoom, Back, reload: place and selection survive
    await open(`?topic=${A}&update=upd_a1_first_ten`);
    await run(`document.querySelector('#rs-viewer').scrollIntoView()`);
    const y0 = await run(`Math.round(window.scrollY)`);
    const src0 = await run(`document.querySelector('#rs-viewer img').getAttribute('src')`);
    await run(`(() => { const s = document.querySelector('[data-dim="t"]'); s.value = '60'; s.dispatchEvent(new Event('change', { bubbles: true })); })()`);
    const after = await run(`({ y: Math.round(window.scrollY), src: document.querySelector('#rs-viewer img').getAttribute('src'), url: location.search })`);
    assert.ok(Math.abs(after.y - y0) <= 2, `place kept when switching (${y0} -> ${after.y})`);
    assert.notEqual(after.src, src0);
    assert.match(after.url, /[?&]t=60/);
    assert.match(after.src, /60k/);
    await run(`(() => { const s = document.querySelector('[data-dim="v"]'); s.value = 'raw'; s.dispatchEvent(new Event('change', { bubbles: true })); })()`);
    await run(`document.querySelector('[data-zoom="A"]').click()`);
    assert.equal(await run(`document.getElementById('rs-zoom').hidden`), false, 'zoom opens');
    assert.match(await run(`location.search`), /[?&]z=A/);
    await shot('4a-zoom');
    await goBack();
    await until(async () => (await run(`document.getElementById('rs-zoom').hidden`)) === true, 'zoom closed by Back');
    const afterBack = await run(`({ y: Math.round(window.scrollY), t: document.querySelector('[data-dim="t"]').value, v: document.querySelector('[data-dim="v"]').value })`);
    assert.deepEqual({ t: afterBack.t, v: afterBack.v }, { t: '60', v: 'raw' }, 'selection kept after zoom + Back');
    assert.ok(Math.abs(afterBack.y - y0) <= 2, 'place kept after Back');
    await goBack();
    await until(async () => (await run(`document.querySelector('[data-dim="v"]').value`)) === 'processed' || (await run(`document.querySelector('[data-dim="v"]').value`)) !== 'raw', 'Back steps to the earlier selection');
    // reload from the address keeps the selection
    await run(`document.querySelector('[data-dim="t"]').value = '60'; document.querySelector('[data-dim="t"]').dispatchEvent(new Event('change', { bubbles: true }))`);
    const url = await run(`location.pathname + location.search`);
    await send('Page.navigate', { url: `${base}${url}` }, sessionId);
    await until(async () => (await run(`document.querySelector('[data-dim="t"]')?.value`)) === '60', 'selection restored from the address');

    // 5. a combination without a figure gives its reason; a fit failure still has raw and processed
    await open(`?topic=${A}&update=upd_a1_first_ten&k=loopOverlay&s=smp_pn02&t=60&h=3&d=30deg&v=fit#figures`);
    const nofit = await text('#rs-viewer');
    assert.match(nofit, /Fit failed/);
    assert.match(nofit, /did not converge/);
    assert.match(nofit, /Show processed/);
    await shot('5-fit-failure');
    await open(`?topic=${A}&update=upd_a1_first_ten&k=loopOverlay&s=smp_pn09&t=60&h=3&d=30deg&v=processed`);
    assert.match(await text('#rs-viewer'), /Read failed[\s\S]*truncated/);
    await open(`?topic=${A}&update=upd_a2_next_ten&k=loopOverlay&s=smp_pn13&t=30&h=3&d=30deg&v=processed`);
    assert.match(await text('#rs-viewer'), /Not comparable[\s\S]*33 Hz/);

    // 6. compare two temperatures: side by side on a computer, stacked on a phone
    await open(`?topic=${A}&update=upd_a1_first_ten&k=loopOverlay&s=smp_pn01&t=30&h=3&d=30deg&v=processed&cmp=temperature&cv=60`);
    const cmp = await run(`(() => { const p = [...document.querySelectorAll('.rs-compare .rs-panel')].map((x) => x.getBoundingClientRect());
      return { n: p.length, sameRow: Math.abs(p[0].top - p[1].top) < 4, leftA: p[0].left, leftB: p[1].left, imgs: document.querySelectorAll('.rs-compare img').length, titles: [...document.querySelectorAll('.rs-panel-title')].map((x) => x.innerText) }; })()`);
    assert.equal(cmp.n, 2);
    assert.equal(cmp.imgs, 2);
    assert.deepEqual(cmp.titles, ['A · 30 K', 'B · 60 K']);
    if (sizeName === 'desktop') assert.ok(cmp.sameRow && cmp.leftB > cmp.leftA + 300, 'two temperatures side by side');
    else assert.ok(!cmp.sameRow && Math.abs(cmp.leftA - cmp.leftB) < 4, 'one column on a phone');
    await quality('compare');
    await run(`document.querySelector('#rs-viewer').scrollIntoView()`);
    await shot('6-compare');
    // two updates
    await open(`?topic=${A}&update=upd_a2_next_ten&k=loopOverlay&s=smp_pn11&t=30&h=3&d=30deg&v=processed&cmp=update&cv=upd_a1_first_ten`);
    assert.match(await text('#rs-viewer'), /No figure was drawn|Not comparable|Drawn|PN11/, 'update compare renders');
    assert.equal(await run(`document.querySelectorAll('.rs-compare .rs-panel').length`), 2);

    // 7. an update without figures reads well
    await open(`?topic=${A}&update=upd_a3_hc_unit`);
    assert.match(await text('#figures ~ *'), /no figures/);
    assert.match(await text('.rs-summary'), /labelled in mT/);
    await quality('no figures');
    await shot('7-no-figures');

    // 8. Sample view and the way back to the Library
    await open('?sample=PN3-a');
    const sample = await run(`({ topics: document.querySelectorAll('[data-section="topics"] .rs-card').length, updates: document.querySelectorAll('[data-section="updates"] .rs-card').length, lib: document.querySelector('a[href^="./index.html?sample="]')?.getAttribute('href') })`);
    assert.equal(sample.topics, 2, 'PN3 is in both topics');
    assert.ok(sample.updates >= 3, 'its updates are listed separately from its topics');
    assert.equal(sample.lib, './index.html?sample=PN3-a');
    await shot('8-sample');
    // A Sample ID of the older form ("PN4||STO|111") links from a report to its Library record and back.
    const older = '?sample=PN4%7C%7CSTO%7C111';
    await open(`?topic=${A}&update=upd_a1_first_ten`);
    const chips = await run(`[...document.querySelectorAll('.rs-sample')].filter((x) => x.textContent.startsWith('PN4-a')).map((x) => x.getAttribute('href'))`);
    assert.ok(chips.length && chips.every((href) => href === `./index.html${older}`), `the report links PN4-a to the Library (${JSON.stringify(chips)})`);
    await send('Page.navigate', { url: `${base}/index.html${older}` }, sessionId);
    await until(async () => await run(`!!document.querySelector('.ov-card[data-open]') && !!document.querySelector('[data-research-for] a[href*="PN4%7C%7CSTO%7C111"]') && !!document.querySelector('[data-research-updates] a')`), 'Library opens a Sample with an older ID and lists its research');
    await open(await run(`new URL(document.querySelector('[data-research-for] a[href*="?sample="]').href).search`));
    assert.equal(await run(`document.querySelector('a[href^="./index.html?sample="]')?.getAttribute('href')`), `./index.html${older}`, 'its research page opens and links back');
    assert.ok(await run(`document.querySelectorAll('[data-section="updates"] .rs-card').length`) >= 1, 'its research page lists updates');
    await send('Page.navigate', { url: `${base}/index.html?sample=PN3-a` }, sessionId);
    await until(async () => await run(`!!document.querySelector('.ov-card[data-open]') && !!document.querySelector('[data-research-for] a[href*="PN3-a"]')`), 'Library opens the linked Sample');
    // The research list is fetched after the row is selected: wait for it (a loaded machine is slower).
    await until(async () => await run(`!!document.querySelector('[data-research-updates]')`), 'Library shows the Research section');
    assert.equal(await run(`!!document.querySelector('[data-research-topics] a[href*="topic="]') && !!document.querySelector('[data-research-updates] a[href*="update="]')`), true, 'Library lists the Sample\'s topics and updates separately');

    // 8a. A script that loads late still gets its section on the first render.
    lateScript = '/research-link.js';
    await send('Page.navigate', { url: `${base}/index.html?sample=PN3-a&late=1` }, sessionId);
    await until(async () => await run(`location.search.includes('late=1') && !!document.querySelector('[data-research-updates]')`), 'Library shows the Research section although its script loaded late');
    lateScript = null;

    // 8b. The page follows SpinLab's publishes by itself (phone only; one run is enough): a new update appears and a new
    // script reloads the page, and neither costs the reader the selection or the place on the page.
    if (sizeName === 'phone') {
      const index = join(site, 'research', 'index.json');
      const topicFile = join(site, 'research', A, 'topic.json');
      const pageFile = join(site, 'topics.html');
      const originals = [index, topicFile, pageFile].map((file) => [file, readFileSync(file, 'utf8')]);
      try {
        const published = JSON.parse(originals[0][1]);
        const topic = JSON.parse(originals[1][1]);
        const last = topic.updateIDs.at(-1);
        const reducedIndex = structuredClone(published);
        const entry = reducedIndex.topics.find((t) => t.id === A);
        entry.updates = entry.updates.filter((u) => u.id !== last);
        entry.latestUpdateID = entry.updates.at(-1).id;
        writeFileSync(index, JSON.stringify(reducedIndex));
        writeFileSync(topicFile, JSON.stringify({ ...topic, updateIDs: topic.updateIDs.filter((id) => id !== last) }));
        await open(`?topic=${A}&tab=figures`);
        const lastTitle = JSON.parse(readFileSync(join(site, 'research', A, 'updates', last, 'update.json'), 'utf8')).title;
        assert.ok(!(await run(`document.querySelector('.rs-history-rows')?.textContent ?? ''`)).includes(lastTitle), 'the newest update is not published yet');
        const pick = await run(`(() => { const s = [...document.querySelectorAll('select[data-dim]')].find((x) => x.options.length > 1);
          s.value = s.options[s.options.length - 1].value; s.dispatchEvent(new Event('change', { bubbles: true }));
          return { dim: s.dataset.dim, value: s.value, search: location.search }; })()`);
        assert.ok(pick.search.length > `?topic=${A}`.length, 'the selection is in the address');
        await run(`window.__marker = 1; window.scrollTo(0, 700)`);
        await sleep(400);
        const before = await run(`({ y: window.scrollY, search: location.search })`);
        assert.ok(before.y > 300, 'the reader is down the page');
        // a new update is published
        writeFileSync(index, originals[0][1]);
        writeFileSync(topicFile, originals[1][1]);
        await run(`window.SpinLabMobileStore.checkForUpdates()`);
        await until(async () => (await run(`document.querySelector('.rs-history-rows')?.textContent ?? ''`)).includes(lastTitle), 'the new update to appear without a reload');
        assert.equal(await run(`window.__marker`), 1, 'the page was redrawn, not reloaded');
        const kept = await run(`({ y: window.scrollY, search: location.search, value: document.querySelector('select[data-dim="${pick.dim}"]')?.value })`);
        assert.equal(kept.search, before.search, 'the address (selection) is kept');
        assert.equal(kept.value, pick.value, 'the selected value is kept');
        assert.ok(Math.abs(kept.y - before.y) <= 5, `the place on the page is kept (${before.y} -> ${kept.y})`);
        // a new script is published
        const old = originals[2][1].match(/mobile-store\.js\?v=([^"']+)/)[1];
        writeFileSync(pageFile, originals[2][1].replaceAll(old, 'a1b2c3d4e5'));
        await run(`window.SpinLabMobileStore.checkForUpdates()`);
        await until(async () => (await run(`window.__marker`)) === undefined && (await run(`document.getElementById('topics-root')?.dataset.state`)) === 'ready', 'the page to reload itself');
        await sleep(400);
        const reloaded = await run(`({ y: window.scrollY, search: location.search, value: document.querySelector('select[data-dim="${pick.dim}"]')?.value })`);
        assert.equal(reloaded.search, before.search, 'the address survives the reload');
        assert.equal(reloaded.value, pick.value, 'the selection survives the reload');
        assert.ok(Math.abs(reloaded.y - before.y) <= 5, `the place survives the reload (${before.y} -> ${reloaded.y})`);
      } finally {
        for (const [file, content] of originals) writeFileSync(file, content);
      }
    }

    // 9. text from JSON is escaped; a damaged or missing file is a visible message, never a blank page
    if (existsSync(join(site, 'hostile', 'topics.html'))) {
      await open('', '/hostile');
      assert.equal(await run(`document.getElementById('topics-root').dataset.state`), 'ready');
      assert.equal(await run(`window.__xss`), undefined, 'no script from the data ran');
      assert.equal(await run(`document.querySelectorAll('#topics-root img[src="x"], #topics-root svg, #topics-root script').length`), 0, 'no markup injected on News');
      await open('?topic=top_xss&tab=figures', '/hostile');
      assert.equal(await run(`window.__xss`), undefined);
      assert.match(await text('#topics-root'), /<img src=x onerror=/, 'markup is shown as text');
      assert.equal(await run(`document.querySelectorAll('#topics-root img[src="x"], #topics-root svg, #topics-root script').length`), 0);
      assert.match(await text('.rs-error'), /Dataset status could not be checked[\s\S]*damaged/);
      assert.match(await text('#rs-figures'), /not valid|no figure|Show/i, 'an unsafe image path is refused');
      assert.equal(await run(`document.querySelectorAll('#rs-figures img').length`), 0, 'no image is requested from an unsafe path');
      await quality('hostile topic');
      await open('?topic=top_damaged', '/hostile');
      assert.equal(await run(`document.getElementById('topics-root').dataset.state`), 'error');
      assert.match(await text('.rs-error'), /damaged/);
      await open('?topic=top_gone', '/hostile');
      assert.match(await text('.rs-error'), /was not found/);
      await open('?topic=top_partial', '/hostile');
      const partial = await run(`document.getElementById('topics-root').textContent`);
      assert.match(partial, /The readable update/);
      assert.match(partial, /upd_p1[\s\S]*damaged|damaged[\s\S]*upd_p1|not valid JSON/i);
      assert.match(partial, /Update upd_p2 was not found/);
      assert.match(partial, /Update upd_p1 is not available|not available|damaged/i);
      await shot('9-damaged-topic');
    }

    // 10. The reading path of #709, clicked through: News -> Research -> comparison -> Library -> back, with old links.
    {
      const followed = [];
      const nav = async (what, url, expect) => {
        if (process.env.RESEARCH_TRACE) console.error('nav', sizeName, what);
        await send('Page.navigate', { url: `${base}${url}` }, sessionId);
        await until(async () => (await run(`document.readyState`)) === 'complete' && (await run(`!!document.querySelector('#topics-root:not([data-state="loading"]), #metadata-body, .new-sample-back')`)), `${what} (${url})`);
        await sleep(300);
        const ok = await run(expect);
        followed.push({ size: sizeName, step: what, url, result: ok ? 'ok' : 'FAILED' });
        assert.ok(ok, `${sizeName}: ${what} (${url})`);
      };
      const click = async (what, selector, expect) => {
        if (process.env.RESEARCH_TRACE) console.error('click', sizeName, what);
        const from = await run(`location.href`);
        await run(`document.querySelector(${JSON.stringify(selector)}).click()`);
        await until(async () => (await run(`location.href`)) !== from || (await run(expect)), `${what}: ${selector}`);
        await sleep(400);
        await until(async () => (await run(`document.readyState`)) === 'complete', `${what} loaded`);
        await until(async () => await run(`document.querySelector('#topics-root')?.dataset.state !== 'loading'`), `${what} drawn`);
        const ok = await run(expect);
        followed.push({ size: sizeName, step: what, url: await run(`location.pathname + location.search`), result: ok ? 'ok' : 'FAILED' });
        assert.ok(ok, `${sizeName}: ${what}`);
      };
      await send('Page.navigate', { url: `${base}/` }, sessionId);
      await until(async () => /news\.html$/.test(await run(`location.pathname`)), 'the bare address opens News');
      await sleep(800);
      await until(async () => (await run(`document.readyState`)) === 'complete' && (await run(`document.getElementById('news-root')?.dataset.state`)) !== 'loading', 'News drawn after the redirect');
      await run(`localStorage.clear()`);
      // A. News: default home, newest first, key figure only where there is one, no figure downloaded for the rest.
      await nav('News is the home', '/topics.html', `document.querySelectorAll('.rs-news-list > li').length === 5 && /Hc unit corrected/.test(document.querySelector('.rs-news-list h3').innerText) && document.querySelector('.site-nav [aria-current="page"]').innerText === 'News'`);
      const mark = requested.length;
      await nav('News again (figures requested)', '/topics.html', `true`);
      const newsPngs = requested.slice(mark).filter((url) => /\.png(\?|$)/.test(url)).length;
      assert.ok(newsPngs <= 5, `News requests only key figures (${newsPngs})`);
      const imgs = await run(`document.querySelectorAll('.rs-news-list img').length`);
      assert.ok(imgs >= 1 && imgs <= 4 && newsPngs <= imgs, `at most one key figure per entry, none for an update without figures (${imgs} images, ${newsPngs} requested)`);
      assert.equal(await run(`[...document.querySelectorAll('.rs-news-list > li')].filter((li) => !li.querySelector('img')).length >= 1`), true, 'an update without figures still has its entry');
      assert.equal(await run(`[...document.querySelectorAll('.rs-news-list > li')].every((li) => li.querySelector('h3 a') && li.querySelector('.rs-news-topic'))`), true, 'title and topic link on every folded research entry');
      assert.equal(await run(`!document.querySelector('.rs-chip') && !/Read report/i.test(document.body.innerText)`), true, 'no chip pills or Read report button on News');
      assert.match(await text('.rs-news-list'), /PN3-a|PN1-a/, 'the Samples of the batch are named');
      const first = await run(`document.querySelector('.rs-news-list > li').getBoundingClientRect().width`);
      if (sizeName === 'phone') {
        assert.ok(first > size.width - 40, 'single column on a phone');
        assert.equal(await run(`Math.round(document.querySelector('.site-nav').getBoundingClientRect().bottom)`), size.height, 'navigation at the bottom of a phone');
      } else {
        assert.equal(await run(`Math.round(document.querySelector('.site-nav').getBoundingClientRect().top)`), 0, 'navigation at the top of a wide screen');
      }
      await quality('news');
      await shot('10a-news');
      // B. Unread view and read state kept in this browser.
      await click('Unread tab', 'a.rs-tab[data-show="unread"]', `/show=unread/.test(location.search) && document.querySelectorAll('.rs-news-list > li').length === 5`);
      await click('Open the newest update', '.rs-news-list h3 a', `/update=/.test(location.search) && document.getElementById('topics-root')?.dataset.state === 'ready'`);
      await goBack();
      await until(async () => /show=unread/.test(await run(`location.search`)) && (await run(`document.querySelectorAll('.rs-news-list > li').length`)) === 4, 'Back keeps the Unread view with the entry now read');
      followed.push({ size: sizeName, step: 'Back to Unread keeps the view', url: await run(`location.pathname + location.search`), result: 'ok' });
      await reload();
      await until(async () => (await run(`document.readyState`)) === 'complete' && (await run(`document.querySelectorAll('.rs-news-list > li').length`)) === 4, 'Refresh keeps read state');
      assert.match(await run(`localStorage.getItem('spinlab.news.read.v1')`), /top_harmonic_ahe\/upd_a3/, 'read state is keyed by topic and update id, so the same update published again is not new');
      await nav('Unread view', '/topics.html?show=unread', `!!document.querySelector('[data-mark-all]')`);
      await run(`setTimeout(() => document.querySelector('[data-mark-all]').click(), 0); true`);
      await until(async () => await run(`!!document.querySelector('[data-empty="unread"]')`), 'Nothing unread after marking all read');
      const checkScrollClear = async (selector, label) => {
        const pos = await run(`(() => {
          const el = document.querySelector(${JSON.stringify(selector)});
          const nav = document.querySelector('.site-nav');
          if (!el || !nav) return null;
          const r = el.getBoundingClientRect();
          const n = nav.getBoundingClientRect();
          return { y: window.scrollY, top: r.top, bottom: r.bottom, navTop: n.top, navBottom: n.bottom, vh: window.innerHeight };
        })()`);
        assert.ok(pos && (pos.y > 0 || (selector === '#figures' && sizeName === 'desktop')), `${label}: scrolled (${JSON.stringify(pos)})`);
        if (sizeName === 'phone') {
          assert.ok(pos.top >= 0 && pos.top < Math.min(pos.vh / 2, pos.navTop - 20), `${label}: clear of bottom nav on phone (${JSON.stringify(pos)})`);
        } else {
          assert.ok(pos.top >= pos.navBottom - 1 && pos.top < pos.vh / 2, `${label}: clear of top nav on desktop (${JSON.stringify(pos)})`);
        }
      };
      // C. Research is by question: News entry -> topic home with the fixed order.
      await nav('Research list', '/topics.html?view=research', `document.querySelectorAll('.rs-cards > li').length === 2 && document.querySelector('.site-nav [aria-current="page"]').innerText === 'Research' && /Now/.test(document.body.innerText)`);
      const listCards = await run(`[...document.querySelectorAll('.rs-cards > li')].map((li) => ({ href: li.querySelector('h3 a').getAttribute('href'), now: li.querySelector('.rs-label')?.parentElement?.innerText.replace(/^Now\\s+/, '').trim() || '', empty: !!li.querySelector('.rs-muted') }))`);
      await quality('research list');
      await shot('10b-research-list');
      for (const card of listCards) {
        await nav(`Compare card vs topic page (${card.href})`, `/${card.href.replace(/^\.\//, '')}`, `document.querySelector('#now-h')?.innerText === 'Current judgement'`);
        const firstRef = await run(`document.querySelector('[data-section="judgement"] .rs-ref')?.innerText.split('\\n')[0].trim() || ''`);
        if (card.now) assert.ok(firstRef && card.now.includes(firstRef.split(' ').slice(1).join(' ')), `card judgement matches topic page (${card.now} vs ${firstRef})`);
        else assert.match(await text('[data-section="judgement"]'), /Nothing is established yet/);
      }
      if (existsSync(join(site, 'judgement_cases', 'topics.html'))) {
        await nav('Judgement edge cases list', '/judgement_cases/topics.html?view=research', `document.querySelectorAll('.rs-cards > li').length === 3`);
        const edgeCards = await run(`[...document.querySelectorAll('.rs-cards > li')].map((li) => ({ href: li.querySelector('h3 a').getAttribute('href'), text: li.innerText }))`);
        for (const card of edgeCards) {
          await nav(`Judgement edge topic (${card.href})`, `/judgement_cases/${card.href.replace(/^\.\//, '')}`, `document.querySelector('#now-h')?.innerText === 'Current judgement'`);
          const topicJudgement = await text('[data-section="judgement"]');
          if (/top_uncertain_only/.test(card.href)) {
            assert.match(await text('[data-section="open"]'), /Two runs disagree/, 'counter-evidence is visible in Open when present');
          }
          if (/top_missing_first_known/.test(card.href)) {
            assert.match(card.text, /Second known claim is established/, 'card uses first valid known claim when known[0] is missing');
            assert.match(topicJudgement, /Second known claim is established/, 'topic page shows the same established claim');
          } else {
            assert.match(card.text, /No established judgement yet/, 'card says no established judgement when synthesis is absent or has no known claim');
            assert.match(topicJudgement, /Nothing is established yet/, 'topic page agrees when synthesis is absent or has no known claim');
          }
        }
      }
      await nav('Research list again', '/topics.html?view=research', `document.querySelectorAll('.rs-cards > li').length === 2`);
      await click('Open a topic', `.rs-cards h3 a[href*="topic=${A}"]`, `document.querySelector('#now-h')?.innerText === 'Current judgement'`);
      assert.equal(await run(`!!document.querySelector('.rs-badge')`), true, 'AI draft is always visible');
      assert.equal(await run(`!!document.querySelector('[data-section="judgement"] .rs-against a')`), true, 'the latest change points at the claim it revises');
      await shot('10c-topic');
      // The corrected judgement keeps its old text and figures at its own update, marked and linked to the correction.
      await nav('The corrected update keeps its old text and figures', `/topics.html?topic=${A}&update=upd_a1_first_ten`, `/PN7 does not follow the 0° reference/.test(document.body.innerText) && !!document.querySelector('.rs-revised a[href*="update="]') && document.querySelectorAll('#rs-figures img').length >= 1`);
      await click('Follow the correction link', '.rs-revised a', `/update=/.test(location.search) && /claim-/.test(location.hash)`);
      await checkScrollClear(await run(`location.hash`), 'correction claim hash');
      assert.match(await text('.rs-report [data-samples]'), /not on this site/, 'a Sample the site does not publish says so');
      // D. Comparison: same substrate only, conditions stated, a missing figure stated, stacked on a phone and side by side on a computer.
      await nav('Two Samples on the same substrate', `/topics.html?topic=${A}&k=loopOverlay&s=smp_pn01&t=30&h=3&d=30deg&v=processed&cmp=sample`, `document.querySelector('[data-align]') !== null && document.querySelectorAll('.rs-compare .rs-panel').length === 2`);
      const options = await run(`[...document.querySelectorAll('[data-cv] option')].map((o) => o.value)`);
      assert.ok(!options.includes('smp_pn20'), 'a Sample on another substrate is not offered');
      assert.match(await text('#rs-viewer'), /not offered: different or unrecorded substrate/);
      assert.equal(await run(`document.querySelector('.rs-align').dataset.align`), 'same');
      const geometry = await run(`(() => { const [a, b] = [...document.querySelectorAll('.rs-compare .rs-panel')].map((p) => p.getBoundingClientRect()); return { stacked: b.top >= a.bottom - 1, sideBySide: b.left >= a.right - 1 && Math.abs(b.top - a.top) < 4 }; })()`);
      if (sizeName === 'phone') assert.ok(geometry.stacked && !geometry.sideBySide, 'comparison stacked on a phone'); else assert.ok(geometry.sideBySide, 'comparison side by side on a computer');
      await checkScrollClear('#rs-viewer', 'saved comparison link (#rs-viewer)');
      await shot('10d-compare-opened');
      await shotOf('10d-compare', '#rs-viewer');
      await nav('Compare with a Sample that has no comparable figure', `/topics.html?topic=${A}&k=loopOverlay&s=smp_pn11&t=30&h=3&d=30deg&v=processed&cmp=sample&cv=smp_pn18`, `/missingReference|No reference|No figure/i.test(document.querySelector('.rs-nofig')?.innerText || '')`);
      await shotOf('10d-compare-missing-reference', '#rs-viewer');
      await nav('Compare with a Sample measured under other conditions', `/topics.html?topic=${A}&k=loopOverlay&s=smp_pn11&t=30&h=3&d=30deg&v=processed&cmp=sample&cv=smp_pn13`, `/33 Hz differs from the reference/.test(document.querySelector('.rs-nofig')?.innerText || '')`);
      await shotOf('10d-compare-not-comparable', '#rs-viewer');
      await nav('Compare two temperatures', `/topics.html?topic=${A}&k=loopOverlay&s=smp_pn01&t=30&h=3&d=30deg&v=processed&cmp=temperature`, `document.querySelector('[data-align]') !== null`);
      // E. Library: Sample record, its topics and its updates separately, and the way back.
      await nav('Library keeps the Sample record', '/index.html?sample=PN3-a', `!!document.querySelector('.ov-card[data-open]') && !!document.querySelector('#search') && !!document.querySelector('#chart-only') && !!document.querySelector('a[href="./new-sample.html"]') && !!document.querySelector('a[href="./growth.html"]')`);
      await until(async () => await run(`!!document.querySelector('[data-research-updates] a')`), 'Library research lists');
      assert.equal(await run(`document.querySelectorAll('[data-research-topics] li').length`), 2, 'both topics');
      assert.ok((await run(`document.querySelectorAll('[data-research-updates] li').length`)) >= 3, 'its updates, listed separately');
      const names = await run(`[...document.querySelectorAll('.ov-card .ov-row-name, .ov-card .ov-open-id')].map((x) => x.innerText.trim())`);
      assert.ok(names.length >= 4 && names.every((n) => n && !/undefined/i.test(n)), `every Library Sample has a name (${JSON.stringify(names)})`);
      await shot('10e-library');
      await click('Library to an update', '[data-research-updates] a', `/update=/.test(location.search)`);
      await nav('A Sample that is not published says so', '/topics.html?sample=PN9-a', `document.querySelector('[data-sample-state="unpublished"]') !== null`);
      await shot('10f-unpublished');
      // F. Old links keep working.
      for (const [what, url, expect, hashTarget] of [
        ['old topic link', `/topics.html?topic=${B}`, `document.querySelector('#now-h')?.innerText === 'Current judgement'`, null],
        ['old update link', `/topics.html?topic=${A}&update=upd_a2_next_ten#claim-c3`, `document.getElementById('topics-root').dataset.state === 'ready' && /PN7 is not an outlier/.test(document.body.innerText)`, '#claim-c3'],
        ['old figure link', `/topics.html?topic=${A}&update=upd_a1_first_ten&k=loopOverlay&s=smp_pn01&t=30&d=30deg&h=3&v=processed#figures`, `document.querySelectorAll('#rs-viewer img').length === 1`, '#figures'],
        ['old Sample link', '/topics.html?sample=PN3-a', `document.querySelectorAll('[data-section="topics"] .rs-card').length === 2`, null],
        ['old Library Sample link', '/?sample=PN3-a', `!!document.querySelector('.ov-card[data-open]')`, null],
        ['old bookmark of the Library home (index.html)', '/index.html', `!!document.querySelector('#ov-list') && !!document.querySelector('.site-nav')`, null],
      ]) {
        await nav(what, url, expect);
        if (hashTarget) await checkScrollClear(hashTarget, what);
      }
      // Open the topic on Figures tab for scroll check
      await nav('Topic page for scrolling', `/topics.html?topic=${A}&tab=figures`, `true`);
      await run(`window.scrollTo(0, 900)`);
      await sleep(500);
      await reload();
      await until(async () => (await run(`document.readyState`)) === 'complete' && (await run(`document.getElementById('topics-root').dataset.state`)) === 'ready', 'refresh');
      await sleep(600);
      const kept = await run(`window.scrollY`);
      assert.ok(Math.abs(kept - 900) < 120, `refresh keeps the place (scrollY ${kept})`);
      followed.push({ size: sizeName, step: 'Refresh keeps the place', url: `/topics.html?topic=${A}&tab=figures`, result: `ok (scrollY ${kept})` });
      // H. Direct New sample URL still works (not in top nav).
      await nav('New sample form accessible directly', '/new-sample.html', `!!document.querySelector('.new-sample-back')`);
      followed.push({ size: sizeName, step: 'Direct New sample entry', url: '/new-sample.html', result: 'ok' });
      writeFileSync(join(captures, `links-followed-${sizeName}.json`), JSON.stringify(followed, null, 1));
    }

    // Screening results (#1115, now in the Analyses tab under #1146): Summary, History and Figures are identical with or without them.
    const summaryAndHistory = `[...document.querySelectorAll('[data-panel="summary"], [data-section="history"]')].map((x) => x.textContent.replaceAll(' (not on this site)', '')).join('\\n')`;
    const allImages = async () => {
      await run(`document.querySelectorAll('img').forEach((x) => { x.loading = 'eager'; })`);
      await until(async () => await run(`[...document.querySelectorAll('img')].every((x) => x.complete && x.naturalWidth > 0)`), 'figures');
    };
    await open(`?topic=${A}`);
    await allImages();
    const plain = await run(summaryAndHistory);
    await open(`?topic=${A}&tab=analyses`, '/screening');
    await allImages();
    assert.equal(await run(summaryAndHistory), plain, 'summary and history are the same as without screening results');
    assert.equal(await run(`document.querySelectorAll('[data-section="screening"] [data-task]').length`), 2, 'one row for each question, whatever its results');
    assert.match(await text('[data-section="screening"] .rs-prov-spinlab'), /SpinLab Computed/);
    const card = await text('[data-task="A"]');
    assert.match(card, /一阶各角度近似相同，二阶或三阶随角度变/);
    assert.match(card, /3 Samples match · 3 cannot be judged · 14 do not match/);
    assert.match(card, /AI checked · not yet by you/);
    assert.doesNotMatch(card, /out of date/, 'the newest result is current');
    assert.match(card, /Earlier results \(1\)/);
    assert.match(await text('[data-section="screening"] [data-task]:nth-child(2)'), /三阶随角度变化最大的样品[^]*1 Sample matches/, 'an earlier question under the same label keeps its own row');
    assert.match(await text('[data-section="screening"] [data-task]:nth-child(2)'), /Not screened with your rule varies\(3w, 30%\)\. The AI used varies\(3w, 40%\)\./);
    assert.doesNotMatch(card, /Not screened with your rule/, 'the newest result used the rule');
    await quality('screening section');
    await shot('12a-screening-topic');
    await open(`?topic=${A}&update=upd_s2_screening`, '/screening');
    await until(async () => await run(`[...document.querySelectorAll('.rs-screen-figs img')].length === 9`), 'the figures of the matches');
    const found = await run(`({ samples: [...document.querySelectorAll('.rs-screen-match h3')].map((x) => x.innerText.split(' ')[0]),
      rows: [...document.querySelectorAll('.rs-screen-match')][0].querySelectorAll('tbody tr').length, rounds: document.querySelectorAll('.rs-rounds > li').length,
      badge: document.querySelector('.rs-badge').innerText, page: document.getElementById('topics-root').innerText })`);
    assert.deepEqual(found.samples, ['PN4-a', 'PN9-a', 'PN16-a']);
    assert.deepEqual([found.rows, found.rounds, found.badge], [3, 3, 'AI checked · not yet by you']);
    assert.match(found.page, /Changed because: 10% lets in Samples/);
    assert.match(found.page, /PN13-a: 2ω is not recorded at 30°/);
    assert.equal(await run(`[...document.querySelectorAll('.rs-screen-match')].filter((x) => x.innerText.includes('one temperature only')).length`), 1, 'a caveat stands at its match only');
    await quality('screening result');
    await allImages();
    await shotOf('12b-screening-result', '#topics-root');
    await run(`document.querySelector('[data-checked]').click()`);
    assert.equal(await text('.rs-badge'), 'Checked by you');
    await open(`?topic=${A}&tab=analyses`, '/screening');
    assert.match(await text('[data-task="A"]'), /Checked by you/);
    await open(`?topic=${A}&update=upd_s1_screening`, '/screening');
    assert.match(await text('#topics-root'), /May be out of date: the measurements changed since \(4 added\)/);
    await open(`?topic=${A}&update=upd_a3_hc_unit`, '/screening');
    assert.doesNotMatch(await text('#topics-root'), /Newer report/, 'a screening result is no newer report');
    // A tool result added alone: in the Symmetry section beside the others, and on a page of its own without a word of an AI.
    await open(`?topic=${A}&tab=analyses`, '/screening');
    assert.deepEqual(await run(`[...document.querySelectorAll('[data-section="tool-symmetry"] [data-tool]')].map((x) => x.dataset.tool)`), ['sym-5e6f7a8b', 'sym-1a2b3c4d']);
    await open(`?topic=${A}&update=upd_r1_results`, '/screening');
    const added = await run(`({ ids: [...document.querySelectorAll('[data-tool]')].map((x) => x.id), marks: [...document.querySelectorAll('[data-provenance]')].map((x) => x.dataset.provenance), page: document.getElementById('topics-root').innerText })`);
    assert.deepEqual(added.ids, ['tool-sym-5e6f7a8b']);
    assert.deepEqual([...new Set(added.marks)], ['spinlab'], 'nothing on it is an AI analysis');
    assert.match(added.page, /no judgement[\s\S]*判断不了几重对称[\s\S]*90°、120°、150°/);
    assert.doesNotMatch(added.page, /AI draft|Newer report/);
    await quality('tool result alone');
    await shotOf('12c-tool-result-alone', '#topics-root');

    results.push(`${sizeName}: ok`);
    await send('Target.closeTarget', { targetId });
  }

  const outside = requested.filter((url) => !url.startsWith(base) && !/^(data|about|blob):/.test(url));
  assert.deepEqual(outside, [], 'no request left this machine');
  console.log(`RESEARCH_TOPICS_PASS ${results.join(', ')} captures=${captures}`);
} finally {
  ws?.close();
  chrome.kill('SIGKILL');
  server.close();
  await sleep(300);
  rmSync(profile, { recursive: true, force: true });
}
