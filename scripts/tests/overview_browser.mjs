// The sample list of the Library in real headless Chrome, at computer and phone width, with 400 made-up Samples (#910).
//   node scripts/tests/overview_browser.mjs <WebLibraryTemplate dir> <captures dir>
// Nothing leaves this machine.
import assert from 'node:assert/strict';
import http from 'node:http';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { extname, join, resolve } from 'node:path';
import { startChrome } from '../start_chrome.mjs';

const template = resolve(process.argv[2]);
const captures = resolve(process.argv[3]);
mkdirSync(captures, { recursive: true });
const chromePath = process.env.SPINLAB_CHROME ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const LOOPS = 400;

// Sample k: 1ω alike at every angle, 3ω differs more the larger k is, 2ω changes sign but is weak. Every tenth has only two angles.
const curves = new Map();
function loop(uid, source, harmonic, angle, temperatureK, deltaR, extra = {}) {
  const id = `${source}/0`;
  const x = [], y = [];
  for (let i = 0; i <= 80; i += 1) {
    const field = i <= 40 ? 2 - i * 0.1 : -2 + (i - 40) * 0.1;
    x.push(field);
    y.push(5e-4 + deltaR * 1e-3 * (i <= 40 ? (field > -0.5 ? 1 : -1) : (field > 0.5 ? 1 : -1)));
  }
  if (!curves.has(uid)) curves.set(uid, {});
  curves.get(uid)[id] = { x, y };
  return { id, harmonic, component: harmonic === 2 ? 'y' : 'x', device: angle === null ? null : `${angle}deg`, temperatureK, currentMA: 1, deltaR, unit: 'Ω',
    ratio: 40, centre: 5e-4, measuredAt: '2026-01-01T00:00:00Z', file: `${source}.lvm`, review: [], origins: { device: 'fileName' }, ...extra };
}
const samples = Array.from({ length: LOOPS }, (_, k) => {
  const uid = `smp_${k}`, loops = [];
  const angles = k % 10 === 9 ? [0, 60] : [0, 30, 60, 90, 120, 150];
  for (const temperatureK of [10, 50]) for (const angle of angles) {
    loops.push(loop(uid, `s${k}_${temperatureK}_${angle}_1`, 1, angle, temperatureK, 1));
    loops.push(loop(uid, `s${k}_${temperatureK}_${angle}_2`, 2, angle, temperatureK, 0.1 * Math.cos((angle * Math.PI) / 180), { ratio: 1 }));
    loops.push(loop(uid, `s${k}_${temperatureK}_${angle}_3`, 3, angle, temperatureK, 0.01 * (1 - (k / LOOPS) * (temperatureK === 10 ? 1 : 0.5) * (angle % 60 ? 1 : 0))));
  }
  return { uid, id: `X${k}||A|001`, name: `X${k} - A(001)`, batch: `X${k}`, loops, tests: { AHE: loops.length }, newest: '2026-01-01T00:00:00Z', stamp: `${k}` };
});
samples[1].loops.push(loop('smp_1', 's1_again', 3, 30, 10, 0.02, { measuredAt: '2026-02-01T00:00:00Z' }));
samples[2].loops.push(loop('smp_2', 's2_lost', null, 30, 10, 0.02), loop('smp_2', 's2_wafer', 3, null, 10, 0.02));
samples[4].loops.filter((l) => l.harmonic === 3).forEach((l) => l.review.push('harmonic taken from the file name'));
samples[3].loops.push(loop('smp_3', 's3_77', 3, 77, 33, 0.02));
// One reading far away from everything else, as the instrument sometimes gives.
samples[6].loops.push(loop('smp_6', 's6_stray', 3, 330, 10, 5, { stray: true, review: ['A reading jumps away'] }));
samples[2].tests.RT = 5; samples[4].tests.MR = 1;
samples.push({ uid: 'smp_rt', id: 'Y1||A|001', name: 'Y1 - A(001)', batch: 'Y1', loops: [], tests: { RT: 2, AFM: 1 }, newest: '2026-05-01T00:00:00Z', stamp: 'rt' });
const pictures = { smp_rt: [['h1/0', 'RT', 'Bridge 1'], ['h1/1', 'RT', 'Bridge 2'], ['h2/0', 'RT', 'Bridge 1'], ['f/0', 'AFM', 'HeightRetrace']], smp_2: [0, 1, 2, 3, 4].map((n) => [`r${n}/0`, 'RT', 'Bridge 1']), smp_4: [['m/0', 'MR', 'Bridge 1']],
  smp_7: [0, 30, 60, 90, 120, 150].flatMap((angle) => [[1, 'X'], [1, 'Y', true], [3, 'X'], [3, 'Y', true]].map(([harmonic, part, beside]) => [`d${angle}/${harmonic}${part}`, 'AHE', part, { harmonic, beside, device: `${angle}deg`, temperatureK: 10 }])) };
// The Library itself: every sample above and one nothing was measured of.
const COUNT = LOOPS + 2;
const library = () => ({ layoutVersion: 2, libraryId: 'lib_test', batches: [], filters: { batchIds: [] }, sourceSummary: { sampleCount: samples.length + 1 }, samples: [...samples, { uid: 'smp_none', id: 'Z1||A|001', name: 'Z1 - A(001)', batch: 'Z1', loops: [] }]
  .map((x) => ({ id: x.id, sampleUID: x.uid, displayName: x.name, batchId: x.batch, metadata: { oxygen: '20' }, orderedMetadata: [], numericTags: [], substrateTokens: [], results: [], notes: '', ...(x.tests ? { rawPlotCount: 4 } : {}) })) });

const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'application/javascript', '.css': 'text/css' };
const requested = [];
let failing = null;
// The cloud queue: what the page sent, whether SpinLab has saved it, and when the site was published last.
let ops = [], applied = false, refuse = false, exportedAt = '2026-02-01T00:00:00Z';
const server = http.createServer((req, res) => {
  const path = decodeURIComponent(new URL(req.url, 'http://x').pathname);
  requested.push(path);
  const json = (value) => { res.writeHead(200, { 'Content-Type': 'application/json' }); res.end(JSON.stringify(value)); };
  if (path === failing) { res.writeHead(500); res.end(); return; }
  if (path === '/raw-plots/overview.json') return json({ schema: 'spinlab.raw-plot-overview/v1', libraryId: 'lib_test', samples });
  if (path === '/data/export_report.json') return json({ exportedAt });
  if (path === '/data/library.json') return json(library());
  if (path === '/api/ops/status') return json({ operations: ops.map((op) => ({ operation_id: op.operation_id, status: applied ? 'applied' : 'accepted', receipt: applied ? { applied_at: '2026-03-01T00:00:00Z' } : null })) });
  if (path === '/api/ops') {
    let body = '';
    req.on('data', (part) => { body += part; });
    req.on('end', () => { if (refuse) { res.writeHead(400); res.end('{}'); return; } ops.push(JSON.parse(body)); json({ status: 'accepted' }); });
    return;
  }
  const uid = /^\/raw-plots\/(curves|samples)\/(smp_\d+)\.json$/.exec(path);
  if (uid?.[1] === 'curves') return json({ schema: 'spinlab.raw-plot-curves/v1', sampleUID: uid[2], curves: curves.get(uid[2]) });
  if (path.startsWith('/raw-plots/samples/') && pictures[path.slice(19, -5)]) return json({ plots: pictures[path.slice(19, -5)].map(([id, test, signal, more]) => ({ id, test, method: test, signal, harmonic: null, image: 'images/a.png', temperatureK: null, device: 'wafer', file: `${id}.dat`, review: id === 'h2/0' ? ['not sure'] : [], ...more })) });
  if (uid) return json({ plots: samples[Number(uid[2].slice(4))].loops.flatMap((l) => [{ id: l.id, test: 'AHE', method: '3w', harmonic: l.harmonic, temperatureK: l.temperatureK, device: l.device, file: l.file, review: [], image: 'images/a.png', signal: 'X' }, { id: l.id.replace('/0', '/1'), test: 'AHE', method: '3w', harmonic: l.harmonic, temperatureK: l.temperatureK, device: l.device, file: l.file, review: [], image: 'images/b.png', signal: 'Y' }]) });
  const file = join(template, path.slice(1));
  if (!MIME[extname(path)] || !existsSync(file)) { res.writeHead(404); res.end(); return; }
  res.writeHead(200, { 'Content-Type': MIME[extname(path)] });
  res.end(readFileSync(file, 'utf8').replaceAll('__ASSET_VERSION__', 'test'));
});
await new Promise((done) => server.listen(0, '127.0.0.1', done));
const base = `http://127.0.0.1:${server.address().port}`;
const { chrome, wsUrl, output } = await startChrome(chromePath, mkdtempSync(join(tmpdir(), 'spinlab-overview-chrome-')));
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
const pending = new Map();
const pageErrors = [];
let nextId = 1, ws;
const send = (method, params = {}, sessionId) => new Promise((done, fail) => {
  const id = nextId++;
  const timer = setTimeout(() => fail(new Error(`${method} was not answered. Chrome: ${output()}`)), 20000);
  pending.set(id, (message) => { clearTimeout(timer); if (message.error) fail(new Error(message.error.message)); else done(message.result); });
  ws.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
});

try {
  ws = new WebSocket(wsUrl);
  await new Promise((done, fail) => { ws.onopen = done; ws.onerror = fail; });
  ws.onmessage = ({ data }) => {
    const message = JSON.parse(data);
    if (message.method === 'Runtime.exceptionThrown') pageErrors.push(message.params.exceptionDetails.exception?.description ?? message.params.exceptionDetails.text);
    if (message.id && pending.has(message.id)) { pending.get(message.id)(message); pending.delete(message.id); }
  };
  for (const size of [{ name: 'desktop', width: 1440, height: 900, scale: 1 }, { name: 'phone', width: 390, height: 844, scale: 2 }]) {
    failing = null;
    ops = []; applied = false; refuse = false; exportedAt = '2026-02-01T00:00:00Z';
    samples.forEach((s) => { delete s.starred; });
    const { browserContextId } = await send('Target.createBrowserContext'); // nothing remembered from the other size
    const { targetId } = await send('Target.createTarget', { url: 'about:blank', browserContextId });
    const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true });
    await send('Runtime.enable', {}, sessionId);
    await send('Emulation.setDeviceMetricsOverride', { width: size.width, height: size.height, deviceScaleFactor: size.scale, mobile: size.name === 'phone' }, sessionId);
    const run = async (body) => {
      const out = await send('Runtime.evaluate', { expression: `(async () => { const $ = (s, r = document) => r.querySelector(s), $$ = (s, r = document) => [...r.querySelectorAll(s)], shown = async (f) => { for (const end = Date.now() + 10000; Date.now() < end && !f(); ) await new Promise((r) => setTimeout(r, 30)); }; ${body} })()`, awaitPromise: true, returnByValue: true }, sessionId);
      if (out.exceptionDetails) throw new Error(out.exceptionDetails.exception?.description ?? 'page error');
      return out.result.value;
    };
    const until = async (condition, what) => {
      for (const end = Date.now() + 15000; Date.now() < end; await sleep(50)) if (await run(`return Boolean(${condition})`).catch(() => false)) return;
      throw new Error(`${size.name}: timed out waiting for ${what}`);
    };
    const shot = async (label) => writeFileSync(join(captures, `${size.name}-${label}.png`), Buffer.from((await send('Page.captureScreenshot', { format: 'png' }, sessionId)).data, 'base64'));
    const open = async () => {
      await send('Page.navigate', { url: `${base}/index.html?view=library` }, sessionId);
      await until(`$('.ov-line', $('.ov-card'))`, 'the loops of the first sample'); // the curves of another one may come before
    };
    const check = async (label, test) => {
      try { await test(); console.log(`ok   ${size.name}: ${label}`); } catch (error) { process.exitCode = 1; console.log(`FAIL ${size.name}: ${label}\n     ${error.message}`); }
    };
    const card = (uid) => `$('.ov-card[data-uid="${uid}"]')`;

    try { await open(); } catch (error) { process.exitCode = 1; console.log(`FAIL ${error.message}`); continue; }
    await check('all samples are on the page, the clearest first, three harmonics side by side with petals below', async () => {
      const seen = await run(`const first = $('.ov-card');
        const tops = $$('.ov-loops .ov-panel', first).map((n) => Math.round(n.getBoundingClientRect().top));
        return { cards: $$('.ov-card').length, first: first.dataset.uid, tops, panels: $$('.ov-loops .ov-panel', first).map((n) => n.dataset.harmonic),
          lines: $$('.ov-loops .ov-panel', first).map((n) => $$('.ov-line', n).length), petals: $$('.ov-petals .ov-panel', first).map((n) => $$('.ov-petal', n).length),
          dots: $$('.ov-petals .ov-panel', first).map((n) => $$('.ov-measured', n).length), height: first.offsetHeight, inFirstRow: $$('.ov-card').filter((n) => n.offsetTop === first.offsetTop).length,
          below: $('.ov-petals', first).getBoundingClientRect().top > tops[0], text: first.innerText, wide: document.documentElement.scrollWidth - innerWidth }`);
      assert.equal(seen.cards, COUNT);
      assert.equal(seen.first, 'smp_398', 'the largest 3ω difference');
      assert.deepEqual(seen.panels, ['1', '2', '3']);
      assert.equal(new Set(seen.tops).size, 1);
      assert.deepEqual(seen.lines, [6, 6, 6]);
      assert.deepEqual(seen.petals, [6, 6, 6]);
      assert.deepEqual(seen.dots, [6, 6, 6], 'an angle that was measured shows even when its petal is too small to see');
      assert.ok(seen.inFirstRow === (size.name === 'phone' ? 1 : 2) && seen.height < 500, `${seen.inFirstRow} in a row, ${seen.height} px high`);
      assert.ok(seen.below && seen.wide <= 0, `wider than the screen by ${seen.wide}`);
      assert.match(seen.text, /10 K · 1 mA/);
    });
    await shot('closed');
    await check('text is at least 12 px and targets on a phone are large enough', async () => {
      const small = await run(`return $$('main *, .site-nav *').filter((n) => [...n.childNodes].some((c) => c.nodeType === 3 && c.textContent.trim()) && n.getClientRects().length && parseFloat(getComputedStyle(n).fontSize) < 12).map((n) => n.className + n.textContent.trim().slice(0, 20)).slice(0, 5)`);
      assert.deepEqual(small, []);
      const low = await run(`return $$('.ov-card')[0].querySelectorAll('button').length && $$('.ov-toggle, .ov-key button', $('.ov-card')).filter((n) => n.getBoundingClientRect().height < ${size.name === 'phone' ? 32 : 24}).length`);
      assert.equal(low, 0);
    });
    await check('only what is near the screen is drawn, through the whole page, and its height does not change', async () => {
      const seen = await run(`const height = document.documentElement.scrollHeight; let most = 0, empty = 0;
        for (let at = 0; at < 12; at += 1) { scrollTo(0, height * at / 12);
          for (let i = 0; i < 100; i += 1) { await new Promise((r) => setTimeout(r, 20)); const view = $$('.ov-card').find((n) => { const b = n.getBoundingClientRect(); return b.top >= 0 && b.top < innerHeight; }); if (!view || $('.ov-line', view)) break; if (i === 99) empty += 1; }
          most = Math.max(most, $$('.ov-loops svg').length); }
        const after = document.documentElement.scrollHeight; scrollTo(0, 0); return { most, empty, change: after - height }`);
      assert.ok(seen.most > 0 && seen.most < 100, `${seen.most} plots at once`);
      assert.equal(seen.empty, 0);
      assert.equal(seen.change, 0);
      assert.ok(requested.filter((p) => p.includes('/curves/')).length < COUNT, 'curves of samples never looked at are not loaded');
    });
    await check('opening switches to the compact single-viewport view with condition selector and thick border; closing restores the list', async () => {
      const seen = await run(`const card = $$('.ov-card')[40]; card.scrollIntoView({ block: 'center' }); await new Promise((r) => setTimeout(r, 100));
        $('.ov-toggle', card).click(); await new Promise((r) => setTimeout(r, 250));
        const open = {
          hasBorder: parseFloat(getComputedStyle(card).borderTopWidth) >= 2,
          hasHeader: Boolean($('.ov-open-header', card)),
          detailHidden: Boolean($('.ov-detail', card)?.hidden),
          hasBody: Boolean($('.ov-open-body', card) || $('.ov-block', card)),
        };
        $('.ov-toggle', card).click(); await new Promise((r) => setTimeout(r, 200));
        const visible = card.getBoundingClientRect(); return { open, blocks: $$('.ov-block', card).length, visible: visible.bottom > 60 && visible.top < innerHeight - 60 }`);
      assert.deepEqual(seen.open, { hasBorder: true, hasHeader: true, detailHidden: true, hasBody: true });
      assert.equal(seen.blocks, 1);
      assert.ok(seen.visible);
    });
    await check('stepping between opened samples moves through the visible list with header stepper buttons', async () => {
      const seen = await run(`scrollTo(0, 0); const first = $$('.ov-card')[0], firstUid = first.dataset.uid, secondUid = $$('.ov-card')[1].dataset.uid;
        $('.ov-toggle', first).click(); await new Promise((r) => setTimeout(r, 200));
        const openCard = () => $('.ov-card[data-open]');
        $('.ov-step-next', openCard()).click(); await new Promise((r) => setTimeout(r, 200));
        const afterNext = openCard()?.dataset.uid;
        $('.ov-step-prev', openCard()).click(); await new Promise((r) => setTimeout(r, 200));
        const afterPrev = openCard()?.dataset.uid;
        $('.ov-toggle', openCard()).click(); await new Promise((r) => setTimeout(r, 150));
        return { firstUid, secondUid, afterNext, afterPrev, closed: !openCard() }`);
      assert.equal(seen.afterNext, seen.secondUid);
      assert.equal(seen.afterPrev, seen.firstUid);
      assert.equal(seen.closed, true);
    });
    await check('pointing at an angle stands it out in all three harmonics, loops and petals; again undoes it', async () => {
      const seen = await run(`const card = $$('.ov-card')[0]; await new Promise((r) => setTimeout(r, 300));
        const lit = () => $$('.ov-line, .ov-petal', card).filter((n) => !n.classList.contains('ov-dim')).map((n) => n.dataset.angle).filter(Boolean), legend = () => $$('.ov-legend .ov-dim', card).length;
        const click = (n) => n.dispatchEvent(new MouseEvent('click', { bubbles: true }));
        const all = lit().length; click($('.ov-petal[data-angle="30"]', card)); const petal = lit().concat(Array(legend()).fill('legend'));
        const dialog = $('#ov-large').open; click($('.ov-line[data-angle="30"]', card)); const none = lit().length;
        $('.ov-key button[data-angle="60"]', card).click(); const key = lit(); $('.ov-key button[data-angle="60"]', card).click();
        return { all, petal, dialog, none, key }`);
      assert.deepEqual(seen, { all: 36, petal: Array(6).fill('30'), dialog: false, none: 36, key: Array(6).fill('60') });
    });
    await check('a plot opens large with the recorded offset, all values and all pictures; closing keeps the place', async () => {
      const seen = await run(`const card = $('.ov-card[data-uid="smp_1"]'); card.scrollIntoView(); for (let i = 0; i < 100 && !$('.ov-line', card); i += 1) await new Promise((r) => setTimeout(r, 30));
        const at = scrollY; $('.ov-panel[data-harmonic="3"] .ov-enlarge', card).click(); await shown(() => $('#ov-large .ov-pictures img') && $('#ov-large tbody tr') && $('#ov-large .ov-y-tick'));
        const large = $('#ov-large'); const axis = () => $$('.ov-y-tick', large).map((n) => n.textContent).join(); const centred = axis();
        const out = { open: large.open, rows: $$('tbody tr', large).length, table: $('table', large).innerText, title: $('h2', large).innerText, pictures: $$('.ov-pictures img', large).length, wide: large.scrollWidth - large.clientWidth };
        $('.ov-offset', large).click(); await shown(() => axis() !== centred); out.offset = axis() !== centred;
        $('.ov-close', large).click(); await shown(() => !large.open && scrollY === at); return { ...out, closed: !large.open, same: scrollY === at, key: $('.ov-key button[data-angle="30"]', card).innerText }`);
      assert.ok(seen.open && seen.closed && seen.same && seen.offset, JSON.stringify(seen));
      assert.equal(seen.rows, 7);
      assert.match(seen.table, /s1_again\.lvm/);
      assert.match(seen.title, /X1 - A\(001\).*3ω/s);
      assert.equal(seen.pictures, 14);
      assert.match(seen.key, /30°\s*×2/);
      assert.ok(seen.wide <= 0);
    });
    await run(`$('.ov-card').scrollIntoView(); $('.ov-card .ov-enlarge').click(); await shown(() => $('#ov-large .ov-pictures img'))`);
    await shot('large');
    await run(`$('.ov-close').click()`);
    await check('a sample with two angles has no empty petal row', async () => {
      const seen = await run(`return [${card('smp_9')}, ${card('smp_8')}].map((n) => Boolean($('.ov-petals', n)))`);
      assert.deepEqual(seen, [false, true]);
    });
    await check('loops still to review say so where they are shown', async () => {
      const seen = await run(`return [${card('smp_4')}, ${card('smp_5')}].map((n) => $$('.ov-loops .ov-panel', n).filter((p) => $('.ov-review', p)).map((p) => p.dataset.harmonic + $('.ov-review', p).title))`);
      assert.deepEqual(seen, [['3harmonic taken from the file name'], []]);
    });
    await check('what is shown and how it is sorted are apart, and every group of plots says which test it is', async () => {
      const seen = await run(`scrollTo(0, 0); await new Promise((r) => setTimeout(r, 100)); const card = ${card('smp_2')}, block = $('.ov-block', card), top = (s) => $(s).getBoundingClientRect();
        return { views: $$('.ov-views button').map((n) => n.textContent.trim() + (n.getAttribute('aria-pressed') === 'true' ? '*' : '')), below: top('#ov-sort').top >= top('.ov-views').bottom, label: $('#ov-sort').closest('label').firstChild.textContent.trim(),
          note: $('#ov-sort-note').innerText, options: $$('#ov-sort option').map((n) => n.textContent), title: $('h3', block).innerText, legend: $('.ov-legend', block).innerText, tests: $$('.ov-measured-tests button', card).map((n) => n.innerText),
          nav: $$('.site-nav a').map((n) => n.textContent), page: document.body.innerText }`);
      assert.deepEqual(seen.views, ['By sample*', 'By test', 'Compare']);
      assert.ok(seen.below && seen.label === 'Sort by', JSON.stringify(seen));
      assert.match(seen.note, /only the order/);
      assert.deepEqual(seen.options, ['Strongest angle dependence first', 'Sample name', 'Newest data first']);
      assert.match(seen.title, /AHE.*field sweep/);
      assert.match(seen.legend, /ΔR > 0.*ΔR < 0/s);
      assert.deepEqual(seen.tests, ['AHE 36', 'RT 5']);
      assert.deepEqual(seen.nav, ['News', 'Research', 'Library', 'New sample']);
      assert.doesNotMatch(seen.page, /workflow/i);
    });
    await check('a loop with a reading that jumps is drawn and marked, and squeezes neither the petals nor the other loops', async () => {
      const seen = await run(`const card = ${card('smp_6')}; card.scrollIntoView({ block: 'center' }); for (let i = 0; i < 100 && !$('.ov-line', card); i += 1) await new Promise((r) => setTimeout(r, 30));
        const third = (row) => $(row + ' .ov-panel[data-harmonic="3"]', card);
        return { petals: $$('.ov-petal', third('.ov-petals')).map((n) => n.dataset.angle), dots: $$('.ov-measured', third('.ov-petals')).length, note: third('.ov-petals').innerText, review: $('.ov-review', third('.ov-loops')).innerText,
          stray: $$('.ov-line[data-angle="330"]', third('.ov-loops')).length, height: $('.ov-line[data-angle="0"]', third('.ov-loops')).getBBox().height }`);
      assert.deepEqual(seen.petals, ['0', '30', '60', '90', '120', '150']);
      assert.equal(seen.dots, 6);
      assert.match(seen.note, /330° left out/);
      assert.match(seen.review, /330°/);
      assert.ok(seen.stray === 1 && seen.height > 60, `${seen.stray} drawn, others ${seen.height} high`);
    });
    await check('by test: the same test of every sample together, one picture of each file, enlarged by a click', async () => {
      await run(`$('[data-view="test"]').click()`);
      const names = () => run(`return $$('.ov-card').filter((n) => !n.hidden).map((n) => n.dataset.uid)`);
      assert.deepEqual(await run(`return $$('#ov-tests [data-test]').map((n) => n.innerText)`), ['AHE 400', 'MR 1', 'RT 2', 'AFM 1']);
      await run(`scrollTo(0, 0); $('#ov-tests [data-test="RT"]').click()`);
      assert.deepEqual((await names()).sort(), ['smp_2', 'smp_rt']);
      await until(`$$('.ov-strip img').length === 5`, 'the pictures');
      const seen = await run(`const card = ${card('smp_rt')}; const out = { each: $$('.ov-strip img', card).length, title: $('.ov-strip h3', card).innerText, more: $('.ov-strip h3', ${card('smp_2')}).innerText, review: $$('.ov-picture', card).map((n) => Boolean($('.ov-review', n))), loops: $$('.ov-card').filter((n) => !n.hidden && $('.ov-block', n)).length,
          sorts: $$('#ov-sort option').map((n) => n.value), sweeps: $('#ov-temperature').getClientRects().length, wide: document.documentElement.scrollWidth - innerWidth };
        $('.ov-picture', card).click(); out.large = !$('#lightbox').hidden; $('#lightbox-close').click(); return out`);
      assert.deepEqual({ ...seen, title: '', more: '', wide: 0 }, { each: 2, title: '', more: '', review: [false, true], loops: 0, sorts: ['name', 'newest'], sweeps: 0, wide: 0, large: true });
      assert.match(seen.title, /RT.*temperature sweep/);
      assert.match(seen.more, /3 of 5/);
      assert.ok(seen.wide <= 0);
      await shot('by-test');
      await run(`$('[data-view="sample"]').click()`);
      assert.equal((await names()).length, COUNT);
    });
    await check('a sample opens in place with drawers for details and recorded data, one at a time', async () => {
      const visible = (s) => `($('${s}')?.getClientRects().length > 0)`;
      await run(`$('.ov-measured-tests [data-test="AFM"]', ${card('smp_rt')}).click()`);
      await until(`$('.raw-plot-test[data-raw-test="AFM"][aria-pressed="true"]')`, 'a test that is not the first one of its sample');
      await run(`$('.ov-measured-tests [data-test="RT"]', ${card('smp_2')}).click()`);
      await until(`$('.raw-plot-test[data-raw-test="RT"][aria-pressed="true"]')`, 'the recorded data of the chosen test');
      const seen = await run(`const card = ${card('smp_2')};
        const rawVisible = !$('.charts-panel', card).hidden;
        const notesInitiallyHidden = Boolean($('.metadata-panel', card).hidden);
        $('.ov-drawer-notes', card).click(); await new Promise((r) => setTimeout(r, 80));
        const notesVisibleAfterClick = !$('.metadata-panel', card).hidden;
        return { inside: card.contains($('.charts-panel')) && card.contains($('#metadata-body')), rawVisible, notesInitiallyHidden, notesVisibleAfterClick,
          plots: $$('.raw-plots .raw-plot-test').map((n) => n.innerText), wide: document.documentElement.scrollWidth - innerWidth }`);
      assert.deepEqual({ ...seen, wide: 0 }, { inside: true, rawVisible: true, notesInitiallyHidden: true, notesVisibleAfterClick: true, plots: ['RT 5'], wide: 0 });
      assert.ok(seen.wide <= 0, `wider by ${seen.wide}`);
      await sleep(200);
      await shot('open-recorded-data');
      const other = await run(`$('.ov-toggle', ${card('smp_3')}).click(); return { open: $$('.ov-card[data-open]').map((n) => n.dataset.uid), inside: ${card('smp_3')}.contains($('.charts-panel')) }`);
      assert.deepEqual(other, { open: ['smp_3'], inside: true });
      assert.equal(await run(`$('.ov-toggle', ${card('smp_3')}).click(); return ${visible('.charts-panel')} || ${visible('.metadata-panel')}`), false);
      await send('Page.navigate', { url: `${base}/index.html?sample=${encodeURIComponent('Z1||A|001')}` }, sessionId);
      await until(`$('.ov-card[data-uid="smp_none"][data-open]')`, 'the sample a link names');
      await run(`$('.ov-drawer-notes', ${card('smp_none')}).click()`);
      await until(`$('.ov-card[data-uid="smp_none"][data-open] #metadata-body .note-section')`, 'the note section inside drawer');
      const linked = await run(`await new Promise((r) => setTimeout(r, 200)); const box = ${card('smp_none')}.getBoundingClientRect(); return { seen: box.top >= 0 && box.top < innerHeight, text: ${card('smp_none')}.innerText }`);
      assert.ok(linked.seen, 'the page is at the sample');
      await open();
      assert.match(await run(`return ${card('smp_none')}.innerText`), /No recorded data/);
      assert.equal(await run(`return $$('.ov-card[data-open]').length`), 0);
    });
    await check('recorded plots are small, what accompanies the signal is folded with its number, sample and test stay in view', async () => {
      await run(`$('.ov-toggle', ${card('smp_7')}).click(); await new Promise((r) => setTimeout(r, 120)); $('.ov-drawer-raw', ${card('smp_7')}).click()`);
      await until(`$('.raw-plot-card', ${card('smp_7')})`, 'the recorded plots');
      const seen = await run(`const card = ${card('smp_7')}, on = () => $$('.raw-plot-card', card).filter((n) => n.getClientRects().length), more = $('.raw-plot-more', card);
        const top = (n) => Math.round(n.getBoundingClientRect().top), out = { first: on().length, signals: [...new Set(on().map((n) => $('.raw-plot-signal', n).textContent))], more: getComputedStyle(more, '::after').content };
        out.perRow = on().filter((n) => top(n) === top(on()[0])).length; out.width = on()[0].offsetWidth;
        on()[1].click(); out.opened = state.lightbox?.index ?? $('#lightbox-image').getAttribute('src'); $('#lightbox-close').click();
        more.click(); out.all = on().length;
        const summary = $('.raw-plot-temperature summary', card);
        out.says = summary.innerText; more.click(); out.again = on().length; $('.ov-toggle', card).click(); return out`);
      assert.deepEqual([seen.first, seen.all, seen.again], [12, 24, 12]);
      assert.deepEqual(seen.signals, ['1ω · X', '3ω · X']);
      assert.match(seen.more, /Show 12 more: 1ω · Y, 3ω · Y/);
      assert.ok(size.name === 'phone' ? seen.perRow === 2 : seen.perRow >= 4, `${seen.perRow} in a row, ${seen.width} px`);
      assert.match(seen.says, /AHE · 10 K\s+24 plots/);
      assert.ok(seen.opened, 'a click opens the plot');
    });
    await check('compare is reached from a sample and leads back to it', async () => {
      const visible = () => run(`const on = (s) => $(s).getClientRects().length > 0; return { list: on('#ov-list'), panel: on('.samples-panel'), controls: on('#compare-controls'), sort: on('#ov-sort'), search: on('#search') }`);
      await run(`$('.ov-toggle', ${card('smp_3')}).click(); $('.ov-compare', ${card('smp_3')}).click(); await new Promise((r) => setTimeout(r, 100))`);
      assert.deepEqual(await visible(), { list: false, panel: true, controls: true, sort: false, search: true });
      assert.equal(await run(`return $('[data-view="compare"]').getAttribute('aria-pressed')`), 'true');
      await shot('compare');
      await run(`$('[data-view="sample"]').click()`);
      assert.deepEqual(await visible(), { list: true, panel: false, controls: false, sort: true, search: true });
      assert.deepEqual(await run(`return $$('.ov-card[data-open]').map((n) => n.dataset.uid)`), ['smp_3']);
      await run(`$('.ov-toggle', ${card('smp_3')}).click()`);
    });
    await check('search, order and temperature', async () => {
      const seen = await run(`const names = () => $$('.ov-card').filter((n) => !n.hidden).map((n) => n.dataset.uid);
        const set = async (s, v, e) => { $(s).value = v; $(s).dispatchEvent(new Event(e, { bubbles: true })); await new Promise((r) => setTimeout(r, 250)); };
        await set('#search', 'x12 ', 'input'); const search = names(); await set('#search', '', 'input');
        await set('#ov-sort', 'name', 'change'); const byName = names().slice(0, 3);
        await set('#ov-temperature', '50', 'change'); scrollTo(0, 0); await new Promise((r) => setTimeout(r, 200)); const at = $('.ov-card .ov-block').dataset.temperature, all = names().length;
        await set('#ov-temperature', '33', 'change'); const only = $$('.ov-card').filter((n) => $('.ov-block', n)).map((n) => n.dataset.uid), kept = names().length;
        const options = $$('#ov-temperature option').map((n) => n.value);
        await set('#ov-temperature', '', 'change'); await set('#ov-sort', 'difference', 'change'); return { search, byName, at, all, only, kept, options }`);
      assert.deepEqual(seen.search, ['smp_12']);
      assert.deepEqual(seen.byName, ['smp_0', 'smp_1', 'smp_2']);
      assert.equal(seen.at, '50');
      assert.deepEqual(seen.only, ['smp_3'], 'a new temperature is there by itself');
      assert.ok(seen.all === COUNT && seen.kept === COUNT, 'choosing a temperature hides no sample');
      assert.deepEqual(seen.options, ['', '10', '33', '50']);
    });
    await check('the inferred half is off, can be shown, and is drawn as inferred', async () => {
      const seen = await run(`scrollTo(0, 0); await shown(() => $('.ov-line', $('.ov-card'))); const count = () => $$('.ov-panel .ov-inferred', $('.ov-card')).length;
        const before = count(); $('#ov-infer').click(); await shown(() => count() === 18); const inferred = count(); $('#ov-infer').click(); await shown(() => count() === 0); return [before, inferred, count()]`);
      assert.deepEqual(seen, [0, 18, 0]);
    });
    await check('what could not be placed is listed with the reason', async () => {
      const text = await run(`$$('#ov-unplaced details').forEach((n) => { n.open = true; }); await new Promise((r) => setTimeout(r, 100)); return $('#ov-unplaced').innerText`);
      assert.match(text, /2 not placed/);
      assert.match(text, /harmonic not known/);
      assert.match(text, /s2_wafer\.lvm/);
    });
    await check('a star is sent as the researcher\'s own, shows at once, survives a reload and filters the list', async () => {
      const state = () => run(`return { on: $$('.ov-star[aria-pressed="true"]').map((n) => n.closest('.ov-card').dataset.uid), shown: $$('.ov-card').filter((n) => !n.hidden).length, filter: $('#ov-starred').disabled }`);
      assert.deepEqual(await state(), { on: [], shown: COUNT, filter: true }, 'without a star the whole list shows');
      await run(`$('.ov-star', ${card('smp_7')}).click()`);
      await until(`$('.ov-star[aria-pressed="true"]')`, 'the star');
      for (let i = 0; i < 60 && !ops.length; i += 1) await sleep(50);
      assert.deepEqual(ops.map((op) => [op.kind, op.target_library_id, op.target, op.baseline, op.payload]), [['starSet', 'lib_test', { sample_uid: 'smp_7' }, {}, { starred: true }]]);
      await run(`$('#ov-starred').click()`);
      assert.deepEqual(await state(), { on: ['smp_7'], shown: 1, filter: false });
      await send('Page.navigate', { url: `${base}/index.html?view=library` }, sessionId);
      await until(`$('.ov-star[aria-pressed="true"]')`, 'the star after a reload, before SpinLab published it');
      assert.equal((await state()).shown, 1, 'the choice is kept');
      // Saved and published: the page now takes it from the Library, also on another device.
      applied = true; exportedAt = '2026-04-01T00:00:00Z'; samples[7].starred = true; samples[8].starred = true;
      await send('Page.navigate', { url: `${base}/index.html?view=library` }, sessionId);
      await until(`$$('.ov-star[aria-pressed="true"]').length === 2`, 'the published stars');
      await run(`$('.ov-star', ${card('smp_8')}).click()`);
      await until(`$$('.ov-star[aria-pressed="true"]').length === 1`, 'taking a star off');
      await run(`$('#ov-starred').click()`);
      assert.equal((await state()).shown, COUNT);
    });
    await check('a star the site refuses goes back and says so', async () => {
      refuse = true;
      await run(`$('.ov-star', ${card('smp_6')}).click()`);
      await until(`$('.ov-star-failed', ${card('smp_6')})`, 'the message');
      assert.equal(await run(`return $('.ov-star', ${card('smp_6')}).getAttribute('aria-pressed')`), 'false');
      refuse = false;
    });
    await check('new data is marked after the first visit, until the sample is opened', async () => {
      assert.equal(await run(`return $$('.ov-new').length`), 0);
      samples[5].loops.push(loop('smp_5', 's5_new', 3, 330, 10, 0.02)); samples[5].stamp = 'more';
      await open();
      assert.deepEqual(await run(`return $$('.ov-new').map((n) => n.closest('.ov-card').dataset.uid)`), ['smp_5']);
      assert.equal(await run(`const c = ${card('smp_5')}; $('.ov-toggle', c).click(); return $$('.ov-new').length`), 0);
      samples[5].loops.pop(); samples[5].stamp = '5';
    });
    await check('the page does not wait for the storage of the browser', async () => {
      const { identifier } = await send('Page.addScriptToEvaluateOnNewDocument', { source: 'indexedDB.open = () => ({});' }, sessionId);
      await send('Page.enable', {}, sessionId);
      try { await open(); } finally { await send('Page.removeScriptToEvaluateOnNewDocument', { identifier }, sessionId); }
      assert.equal(await run(`return $$('.ov-star').length`), COUNT);
    });
    await check('curves that do not load say so and come back later', async () => {
      failing = '/raw-plots/curves/smp_398.json';
      await send('Page.navigate', { url: `${base}/index.html?view=library` }, sessionId);
      await until(`$('.ov-card[data-uid="smp_398"] .ov-failed')`, 'the message');
      failing = null;
      await run(`scrollTo(0, 9000); await new Promise((r) => setTimeout(r, 300)); scrollTo(0, 0)`);
      await until(`$('.ov-card[data-uid="smp_398"] .ov-line')`, 'the loops');
    });
    assert.deepEqual(pageErrors, [], 'no script error on the page');
  }
} catch (error) {
  process.exitCode = 1;
  console.log(`FAIL ${error.stack}`);
} finally {
  chrome.kill();
  server.close();
  setTimeout(() => process.exit(), 1500);
}
