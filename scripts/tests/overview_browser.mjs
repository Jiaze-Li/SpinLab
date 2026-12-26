// The pure white v2 Library page in real headless Chrome, at desktop and phone width (#936, #947, #926, #922).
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
const MEASURED_COUNT = 24; // X0..X22 + Y1 (RT/AFM)
const UNMEASURED_COUNT = 1; // Z1
const PAUSED_COUNT = 1; // P1 (measured, paused by default)
const TRASHED_COUNT = 1; // T1 (deletedAt set)
const VISIBLE_DEFAULT_COUNT = MEASURED_COUNT; // measuredOnly=true, showPaused=false, trashed excluded

const curves = new Map();
function loop(uid, source, harmonic, angle, temperatureK, deltaR, extra = {}) {
  const id = `${source}/0`;
  const x = [], y = [];
  for (let i = 0; i <= 80; i += 1) {
    const field = i <= 40 ? 2 - i * 0.1 : -2 + (i - 40) * 0.1;
    x.push(field);
    y.push(5e-4 + deltaR * 1e-3 * (i <= 40 ? (field > -0.4 ? 1 : -1) : (field > 0.4 ? 1 : -1)));
  }
  if (!curves.has(uid)) curves.set(uid, {});
  curves.get(uid)[id] = { x, y };
  return {
    id, harmonic, component: harmonic === 2 ? 'y' : 'x', device: angle === null ? null : `${angle}deg`,
    temperatureK, currentMA: 1, deltaR, unit: 'Ω', hcT: 0.2 + temperatureK * 0.002,
    ratio: 40, centre: 5e-4, measuredAt: extra.measuredAt ?? '2026-01-10T00:00:00Z',
    file: `${source}.lvm`, review: [], origins: { device: 'fileName' }, ...extra,
  };
}

const substrates = ['STO(110)', 'o STO(110)', 'b STO(110)', 'HF STO(110)', 'STO(001)', 'STO(111)'];
const overviewSamples = Array.from({ length: 23 }, (_, k) => {
  const uid = `smp_${k}`, loops = [], series = [];
  const angles = k === 9 ? [0, 60] : [0, 30, 60, 90];
  // 70 K covers most samples (22 of 23, all except k === 5); 30 K covers 12, 50 K covers 13, and k === 0 has all three.
  const temps = k === 5 ? [30, 50] : k === 0 ? [30, 50, 70] : k % 2 === 0 ? [30, 70] : [50, 70];
  const dateDay = String(1 + (k % 20)).padStart(2, '0');
  const measuredAt = k === 11 ? '' : `2026-01-${dateDay}T12:00:00Z`;
  for (const temperatureK of temps) {
    for (const angle of angles) {
      for (const h of [1, 2, 3]) {
        if (k === 8 && (h === 1 || h === 2)) continue; // partial harmonic sample
        const deltaR = h === 1 ? 0.5 : h === 2 ? 0.1 * Math.cos((angle * Math.PI) / 180) : 0.04 * (1 - 0.5 * (angle % 60 ? 1 : 0));
        const l = loop(uid, `s${k}_${temperatureK}_${angle}_${h}`, h, angle, temperatureK, deltaR, { measuredAt });
        loops.push(l);
        series.push({ ...l, test: 'AHE', xQuantity: 'field', signal: `${h}w ${l.component.toUpperCase()}`, fieldT: null, geometry: 'rxy' });
      }
    }
  }
  const tests = { AHE: loops.length };
  if (k === 0 || k === 2) {
    const rtId = `rt_${k}/0`;
    curves.get(uid)[rtId] = { x: [10, 100, 300], y: [80, 120, 200] };
    series.push({ id: rtId, test: 'RT', xQuantity: 'temperature', signal: 'Bridge 1', harmonic: null, component: null, device: '0deg', temperatureK: null, currentMA: null, fieldT: 0, geometry: 'rxx', measuredAt, file: `rt_${k}.dat`, review: [], origins: {} });
    tests.RT = 1;
  }
  if (k === 0 || k === 4) {
    const mrId = `mr_${k}/0`;
    const mx = [-4, -2, 0, 2, 4, 2, 0, -2, -4];
    const my = [104, 102, 100, 102, 104, 102, 100, 102, 104];
    curves.get(uid)[mrId] = { x: mx, y: my, mr: my.map((v) => ((v - 100) / 100) * 100) };
    series.push({ id: mrId, test: 'MR', xQuantity: 'field', signal: 'Bridge 1', harmonic: null, component: null, device: '0deg', temperatureK: 10, currentMA: null, fieldT: null, geometry: 'rxx', mrR0: 100, measuredAt, file: `mr_${k}.dat`, review: [], origins: {} });
    tests.MR = 1;
  }
  if (k === 0) {
    const ivId = `iv_${k}/0`;
    curves.get(uid)[ivId] = { x: [-2, -1, 0, 1, 2], y: [-0.2, -0.1, 0, 0.1, 0.2] };
    series.push({ id: ivId, test: 'IV', xQuantity: 'current', signal: '1st X', harmonic: null, component: 'x', device: '0deg', temperatureK: 10, currentMA: null, fieldT: null, geometry: null, ivFit: { slope: 0.1, intercept: 0 }, measuredAt, file: `iv_${k}.lvm`, review: [], origins: {} });
    tests.IV = 1;
  }
  return {
    uid, id: `X${k}||A|${k}`, name: `X${k} - ${substrates[k % substrates.length]}`, batch: `X${k}`,
    loops, series, tests, newest: measuredAt, stamp: `st_${k}`,
    ...(k === 1 ? { needAngles: true } : {}),
  };
});
// Unplaced loop sample
overviewSamples[2].loops.push(loop('smp_2', 's2_lost', null, 30, 10, 0.02));
// RT/AFM-only sample (no AHE)
overviewSamples.push({
  uid: 'smp_rt', id: 'Y1||A|001', name: 'Y1 - STO(001)', batch: 'Y1',
  loops: [], series: [], tests: { RT: 2, AFM: 1 }, newest: '2026-01-25T00:00:00Z', stamp: 'rt',
});
// Paused sample (measured at a paused-only temperature 99 K, hidden by default)
overviewSamples.push({
  uid: 'smp_paused', id: 'P1||A|001', name: 'P1 - STO(110)', batch: 'P1',
  loops: [loop('smp_paused', 'p1_99_0_1', 1, 0, 99, 0.5)],
  series: [], tests: { AHE: 1 }, newest: '2026-01-24T00:00:00Z', stamp: 'p1', paused: true,
});

const pictures = {
  smp_rt: [['h1/0', 'RT', 'Bridge 1'], ['h2/0', 'RT', 'Bridge 1'], ['f/0', 'AFM', 'HeightRetrace']],
  smp_2: [['r0/0', 'RT', 'Bridge 1'], ['r1/0', 'RT', 'Bridge 1']],
};

const resultCatalog = {
  definitions: [
    { definitionID: 'r_hand', name: 'Tc', unit: 'K', qualifier: '' },
    { definitionID: 'r_comp', name: 'R_AHE', unit: 'Ω', qualifier: '70 K' },
    { definitionID: 'r_legacy', name: 'Hc', unit: 'T', qualifier: '30 K' },
  ],
};

function makeGrowth() {
  const tags = [
    { id: 'material', label: 'Material', unit: null },
    { id: 'growthTemperature', label: 'Growth Temperature', unit: '°C' },
    { id: 'oxygenPressure', label: 'Oxygen Pressure', unit: 'mTorr' },
    { id: 'frontEnergy', label: 'Front Energy', unit: 'mJ' },
    { id: 'growthPulseCount', label: 'Growth Pulses', unit: 'pulses' },
  ];
  const growths = overviewSamples.map((s, idx) => ({
    id: `g_${s.batch}`, batchId: s.batch, order: 1, typeId: 'pld', typeLabel: 'PLD', occurredOn: '2026-01-01',
    participants: [{ uid: s.uid, state: 'active' }],
    parameters: [
      { tag: 'material', label: 'Material', value: idx % 5 === 0 ? 'LSMO' : 'SRO', display: idx % 5 === 0 ? 'LSMO' : 'SRO', unit: null },
      { tag: 'growthTemperature', label: 'Growth Temperature', value: idx === 1 ? 680 : 700, display: idx === 1 ? '680 °C' : '700 °C', unit: '°C' },
      { tag: 'oxygenPressure', label: 'Oxygen Pressure', value: 100, display: '100 mTorr', unit: 'mTorr' },
      { tag: 'frontEnergy', label: 'Front Energy', value: 80, display: '80 mJ', unit: 'mJ' },
      { tag: 'growthPulseCount', label: 'Growth Pulses', value: idx === 3 ? 15000 : 20000, display: idx === 3 ? '15000 pulses' : '20000 pulses', unit: 'pulses' },
    ],
  }));
  return { tags, growths, batches: overviewSamples.map((s) => ({ batchId: s.batch, tailGrowthId: `g_${s.batch}` })) };
}

const library = () => ({
  layoutVersion: 2,
  libraryId: 'lib_test',
  publishVersion: 'pub_test',
  resultCatalog,
  growth: makeGrowth(),
  batches: [],
  filters: { batchIds: [] },
  sourceSummary: { sampleCount: MEASURED_COUNT + UNMEASURED_COUNT + PAUSED_COUNT + TRASHED_COUNT },
  samples: [
    ...overviewSamples.map((x, idx) => ({
      id: x.id, sampleUID: x.uid, displayName: x.name, batchId: x.batch,
      substrateDisplay: idx < 23 ? substrates[idx % substrates.length] : (x.uid === 'smp_paused' ? 'STO(110)' : 'STO(001)'),
      metadata: {}, orderedMetadata: [], numericTags: {}, numericDisplay: {},
      notes: '', notesHash: 'sha256:' + '0'.repeat(64),
      rawPlotCount: x.tests ? 4 : 0,
      ...(x.paused ? { paused: true } : {}),
      ...(x.needAngles ? { needAngles: true } : {}),
      results: x.uid === 'smp_0' ? {
        r_hand: { value: 148.5, updatedAt: '2026-01-10T10:00:00Z', method: { handEntered: true } },
        r_comp: {
          value: 0.42, updatedAt: '2026-01-11T10:00:00Z',
          method: { extraction: 'HFE', signal: '3ω X', algorithm: 2 },
          sources: [{ sampleUID: 'smp_0', datasetID: 'dst_abc', revision: 1 }],
          confirmations: ['Confirmed saturation window (confirmed by the user)'],
        },
        r_legacy: { value: 0.31, updatedAt: '2026-01-09T10:00:00Z' },
      } : {},
    })),
    {
      id: 'Z1||A|001', sampleUID: 'smp_none', displayName: 'Z1 - STO(001)', batchId: 'Z1',
      substrateDisplay: 'STO(001)', metadata: {}, orderedMetadata: [], numericTags: {}, numericDisplay: {},
      results: {}, notes: '', notesHash: 'sha256:' + '0'.repeat(64),
    },
    {
      id: 'T1||A|001', sampleUID: 'smp_trashed', displayName: 'T1 - STO(001)', batchId: 'T1',
      substrateDisplay: 'STO(001)', metadata: {}, orderedMetadata: [], numericTags: {}, numericDisplay: {},
      results: {}, notes: '', deletedAt: '2026-01-15T00:00:00Z',
    },
  ],
});

const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'application/javascript', '.css': 'text/css' };
let ops = [], applied = false, refuse = false, exportedAt = '2026-02-01T00:00:00Z';
const server = http.createServer((req, res) => {
  const path = decodeURIComponent(new URL(req.url, 'http://x').pathname);
  const json = (value) => { res.writeHead(200, { 'Content-Type': 'application/json' }); res.end(JSON.stringify(value)); };
  if (path === '/raw-plots/overview.json') return json({ schema: 'spinlab.raw-plot-overview/v1', libraryId: 'lib_test', samples: overviewSamples });
  if (path === '/data/export_report.json') return json({ exportedAt });
  if (path === '/data/library.json') return json(library());
  if (path === '/api/ops/status') return json({ operations: ops.map((op) => ({ operation_id: op.operation_id, status: applied ? 'applied' : 'accepted', receipt: applied ? { applied_at: '2026-03-01T00:00:00Z' } : null })) });
  if (path === '/api/ops') {
    let body = '';
    req.on('data', (part) => { body += part; });
    req.on('end', () => { if (refuse) { res.writeHead(400); res.end('{}'); return; } ops.push(JSON.parse(body)); json({ status: 'accepted' }); });
    return;
  }
  const uidMatch = /^\/raw-plots\/(curves|samples)\/(smp_[a-z0-9_]+)\.json$/.exec(path);
  if (uidMatch?.[1] === 'curves') return json({ schema: 'spinlab.raw-plot-curves/v1', sampleUID: uidMatch[2], curves: curves.get(uidMatch[2]) ?? {} });
  if (uidMatch?.[1] === 'samples') {
    const uid = uidMatch[2];
    if (pictures[uid]) return json({ plots: pictures[uid].map(([id, test, signal]) => ({ id, test, method: test, signal, harmonic: null, image: 'images/a.png', temperatureK: null, device: 'wafer', file: `${id}.dat`, review: [] })) });
    const s = overviewSamples.find((item) => item.uid === uid);
    return json({ plots: (s?.loops ?? []).map((l) => ({ id: l.id, test: 'AHE', method: '3w', harmonic: l.harmonic, temperatureK: l.temperatureK, device: l.device, file: l.file, review: [], image: 'images/a.png', signal: l.component.toUpperCase() })) });
  }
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
    ops = []; applied = false; refuse = false; exportedAt = '2026-02-01T00:00:00Z';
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
    const until = async (condition, what) => {
      for (const end = Date.now() + 15000; Date.now() < end; await sleep(50)) if (await run(`return Boolean(${condition})`).catch(() => false)) return;
      throw new Error(`${size.name}: timed out waiting for ${what}`);
    };
    const shot = async (label) => writeFileSync(join(captures, `${size.name}-${label}.png`), Buffer.from((await send('Page.captureScreenshot', { format: 'png' }, sessionId)).data, 'base64'));
    const open = async (query = '?view=library') => {
      await send('Page.navigate', { url: `${base}/index.html${query}` }, sessionId);
      await until(`$$('.ov-card').length > 0 && $('#ov-count').textContent !== 'Loading…'`, 'sample cards');
    };
    const check = async (label, test) => {
      try { await test(); console.log(`ok   ${size.name}: ${label}`); } catch (error) { process.exitCode = 1; console.log(`FAIL ${size.name}: ${label}\n     ${error.message}`); }
    };
    const card = (uid) => `$('.ov-card[data-uid="${uid}"]')`;

    await open();

    await check('List is default, pure white #ffffff, zero forbidden #936 labels, and trashed/paused/unmeasured excluded by default', async () => {
      const seen = await run(`const visible = $$('.ov-card').filter((n) => !n.hidden).map((n) => n.dataset.uid);
        return {
          bodyBg: getComputedStyle(document.body).backgroundColor,
          activeView: $('#library-mode-tabs [aria-pressed="true"]')?.dataset.view,
          visibleCount: visible.length,
          hasTrashed: visible.includes('smp_trashed'),
          hasPaused: visible.includes('smp_paused'),
          hasUnmeasured: visible.includes('smp_none'),
          firstUid: visible[0],
          lastUid: visible[visible.length - 1],
          sortOpts: $$('#ov-sort option').map((o) => o.value),
          globalCounts: $('#global-counts').textContent,
          bodyText: document.body.innerText,
          hasNoTopInfer: !$('#ov-infer'),
          wide: document.documentElement.scrollWidth - innerWidth,
        }`);
      assert.equal(seen.bodyBg, 'rgb(255, 255, 255)');
      assert.equal(seen.activeView, 'list');
      assert.equal(seen.visibleCount, VISIBLE_DEFAULT_COUNT);
      assert.equal(seen.hasTrashed, false, 'trashed sample must not appear (#947)');
      assert.equal(seen.hasPaused, false, 'paused sample hidden by default');
      assert.equal(seen.hasUnmeasured, false, 'unmeasured sample hidden by default');
      assert.equal(seen.firstUid, 'smp_rt', 'Latest measurement first');
      assert.equal(seen.lastUid, 'smp_11', 'Undated sample sorted last');
      assert.deepEqual(seen.sortOpts, ['newest', 'name']);
      assert.equal(seen.hasNoTopInfer, true);
      assert.match(seen.globalCounts, /25 measured|24 measured/, 'counts exclude trashed sample');
      assert.doesNotMatch(seen.bodyText, /Strongest|Clearest|To review|待核对/);
      assert.ok(seen.wide <= 0, `horizontal overflow ${seen.wide}px`);
    });

    await check('List Growth sub-columns and Measured fixed slots align vertically and text >= 12px', async () => {
      const seen = await run(`const rows = $$('.ov-card:not([hidden]) .ov-row-growth');
        const colLefts = [0, 1, 2, 3].map((i) => new Set(rows.slice(0, 6).map((r) => Math.round(r.children[i].getBoundingClientRect().right))).size);
        const measRows = $$('.ov-card:not([hidden]) .ov-row-measured');
        const slotLefts = [0, 1, 2, 3, 4, 5, 6].map((i) => new Set(measRows.slice(0, 6).map((r) => Math.round(r.children[i].getBoundingClientRect().left))).size);
        const small = $$('main *, .site-nav *').filter((n) => [...n.childNodes].some((c) => c.nodeType === 3 && c.textContent.trim()) && n.getClientRects().length && parseFloat(getComputedStyle(n).fontSize) < 12).map((n) => n.className + ':' + n.textContent.trim().slice(0, 20)).slice(0, 5);
        const mono = $$('main *').filter((n) => n.getClientRects().length && /mono/i.test(getComputedStyle(n).fontFamily)).length;
        return { colLefts, slotLefts, small, mono, row0Text: rows[0]?.innerText, sample1Tag: ${card('smp_1')}.innerText };`);
      if (size.name === 'desktop') {
        assert.deepEqual(seen.colLefts, [1, 1, 1, 1], 'Growth 4 sub-columns must align right edge vertically');
        assert.deepEqual(seen.slotLefts, [1, 1, 1, 1, 1, 1, 1], 'Measured 7 slots must align left edge vertically');
      }
      assert.deepEqual(seen.small, [], 'every visible text node must be >= 12px');
      assert.equal(seen.mono, 0, 'no monospace font allowed');
      assert.match(seen.sample1Tag, /Add angles/);
    });
    await shot('list');

    await check('Material dropdown, Substrate orientation grouping, and Filters popover work', async () => {
      const seen = await run(`
        const orientBtns = $$('#ov-orientations button').map((b) => b.dataset.orientation);
        $('[data-orientation="STO(110)"]', $('#ov-orientations')).click();
        const sto110 = $$('.ov-card:not([hidden])').length;
        $('#ov-material').value = 'LSMO'; $('#ov-material').dispatchEvent(new Event('change', { bubbles: true }));
        const lsmo110 = $$('.ov-card:not([hidden])').length;
        $('#ov-material').value = 'all'; $('#ov-material').dispatchEvent(new Event('change', { bubbles: true }));
        $('[data-orientation="all"]', $('#ov-orientations')).click();
        $('#ov-filters-toggle').click();
        $('#ov-show-paused').click();
        const withPaused = $$('.ov-card:not([hidden])').some((c) => c.dataset.uid === 'smp_paused');
        $('#ov-show-paused').click();
        $('#ov-need-angles').click();
        const needOnly = $$('.ov-card:not([hidden])').map((c) => c.dataset.uid);
        $('#ov-need-angles').click();
        $('#ov-measured-only').click();
        const withUnmeasured = $$('.ov-card:not([hidden])').some((c) => c.dataset.uid === 'smp_none');
        $('#ov-measured-only').click();
        $('#ov-filters-toggle').click();
        return { orientBtns, sto110, lsmo110, withPaused, needOnly, withUnmeasured };`);
      assert.ok(seen.orientBtns.includes('STO(110)') && seen.orientBtns.includes('STO(001)'));
      assert.ok(!seen.orientBtns.some((o) => /^(o|b|HF)\s/.test(o)), 'treatment stripped from orientation group');
      assert.ok(seen.sto110 > 0 && seen.lsmo110 > 0 && seen.lsmo110 <= seen.sto110);
      assert.equal(seen.withPaused, true);
      assert.deepEqual(seen.needOnly, ['smp_1']);
      assert.equal(seen.withUnmeasured, true);
    });

    await check('Scan by plot hides paused and unmeasured cards (computed display: none)', async () => {
      await run(`$('[data-view="scan"]').click()`);
      await sleep(100);
      const seen = await run(`return {
        pausedDisplay: getComputedStyle(${card('smp_paused')}).display,
        unmeasuredDisplay: getComputedStyle(${card('smp_none')}).display,
        trashedExists: Boolean(${card('smp_trashed')}),
        visibleCount: $$('.ov-card:not([hidden])').length,
      }`);
      assert.equal(seen.pausedDisplay, 'none', 'paused card must have display: none in Scan view');
      assert.equal(seen.unmeasuredDisplay, 'none', 'unmeasured card must have display: none in Scan view');
      assert.equal(seen.trashedExists, false, 'trashed card must not exist in DOM');
      assert.equal(seen.visibleCount, VISIBLE_DEFAULT_COUNT);
    });

    await check('Scan by plot defaults to most-covered temperature (70 K) with honest empty states and no verdicts', async () => {
      await run(`${card('smp_0')}.scrollIntoView({ block: 'center' })`);
      await until(`$$('.ov-card[data-uid="smp_0"] .ov-line').length > 0`, 'scan plots');
      await sleep(200);
      const seen = await run(`const tempActive = $('#ov-temp-tabs button[aria-pressed="true"]')?.dataset.temp;
        const missingText = ${card('smp_5')}.innerText;
        const partialText = ${card('smp_8')}.innerText;
        const card0 = ${card('smp_0')};
        return {
          tempActive,
          missingText,
          partialText,
          headerWrapped: $('.ov-scan-head', card0)?.getBoundingClientRect().height > 54,
          card0Text: card0.innerText,
          wide: document.documentElement.scrollWidth - innerWidth,
        }`);
      assert.equal(seen.tempActive, '70', 'default temperature is 70 K covering the most samples');
      assert.match(seen.missingText, /Not measured at 70 K/);
      assert.match(seen.missingText, /Measured at 30 K, 50 K/);
      assert.match(seen.partialText, /No 1ω/);
      assert.match(seen.partialText, /No 2ω/);
      assert.match(seen.card0Text, /1ω \d+%/);
      if (size.name === 'desktop') assert.equal(seen.headerWrapped, false, 'scan card header stays single-line');
      assert.ok(seen.wide <= 0);
    });
    await shot('scan');

    await check('Enlarge loop modal opens with recorded-offset toggle and closes', async () => {
      await run(`$('.ov-enlarge', ${card('smp_0')}).click()`);
      await until(`$('#ov-large').open && $('#ov-large .ov-plot svg')`, 'enlarged plot modal');
      const seen = await run(`const hasOffset = Boolean($('#ov-large .ov-offset'));
        const hasTable = $$('#ov-large .ov-table tbody tr').length > 0;
        const title = $('#ov-large-title')?.textContent ?? '';
        $('#ov-large .ov-offset').click();
        const checked = $('#ov-large .ov-offset').checked;
        $('#ov-large .ov-close').click();
        return { hasOffset, hasTable, title, checked, closed: !$('#ov-large').open };`);
      assert.equal(seen.hasOffset, true);
      assert.equal(seen.hasTable, true);
      assert.match(seen.title, /70 K/);
      assert.equal(seen.checked, true);
      assert.equal(seen.closed, true);
    });

    await check('Scan by plot switches temperature tabs (50 K) and non-AHE plot types (R–T, MR, I–V, AFM)', async () => {
      const tempsDefault = await run(`return $$('#ov-temp-tabs button').map((b) => b.dataset.temp)`);
      assert.equal(tempsDefault.includes('99'), false, 'paused-only temperature 99 K excluded when Show paused is unchecked');
      await run(`$('#ov-filters-toggle').click(); $('#ov-show-paused').click(); $('#ov-filters-toggle').click();`);
      await sleep(100);
      const tempsWithPaused = await run(`return $$('#ov-temp-tabs button').map((b) => b.dataset.temp)`);
      assert.equal(tempsWithPaused.includes('99'), true, 'paused-only temperature 99 K appears when Show paused is checked');
      await run(`$('#ov-temp-tabs button[data-temp="99"]').click()`);
      await sleep(80);
      await run(`$('#ov-filters-toggle').click(); $('#ov-show-paused').click(); $('#ov-filters-toggle').click();`);
      await sleep(100);
      const tempsAfterHide = await run(`return { temps: $$('#ov-temp-tabs button').map((b) => b.dataset.temp), active: $('#ov-temp-tabs button[aria-pressed="true"]')?.dataset.temp }`);
      assert.equal(tempsAfterHide.temps.includes('99'), false, '99 K removed again when Show paused is unchecked');
      assert.equal(tempsAfterHide.active, '70', 'active temp falls back to most-covered non-paused 70 K');
      await run(`$('#ov-temp-tabs button[data-temp="50"]').click()`);
      await sleep(100);
      const t50 = await run(`return { active: $('#ov-temp-tabs button[aria-pressed="true"]')?.dataset.temp, smp2Text: ${card('smp_2')}.innerText }`);
      assert.equal(t50.active, '50');
      assert.match(t50.smp2Text, /Not measured at 50 K/);
      await run(`$('#ov-tests button[data-test="RT"]').click()`);
      await sleep(150);
      await run(`${card('smp_0')}.scrollIntoView({ block: 'center' })`);
      await until(`Boolean($('.ov-scan-combined[data-test="RT"] svg', ${card('smp_0')}))`, 'RT combined plot');
      const rtHiddenTemp = await run(`return $('#ov-temp-tabs').hidden`);
      assert.equal(rtHiddenTemp, true, 'temperature tabs hide for non-AHE plot types');
      await run(`$('#ov-tests button[data-test="MR"]').click();`);
      await sleep(100);
      await run(`$('#ov-tests button[data-test="IV"]').click();`);
      await sleep(100);
      await run(`$('#ov-tests button[data-test="AFM"]').click();`);
      await sleep(100);
      const afmStrip = await run(`return Boolean($('.ov-strip[data-test="AFM"]', ${card('smp_rt')}))`);
      assert.equal(afmStrip, true);
      await run(`$('#ov-tests button[data-test="AHE"]').click(); $('#ov-temp-tabs button[data-temp="70"]').click();`);
      await sleep(100);
    });

    await check('Opened sample applies #922 3 fixes, local inferred half, and #926 result provenance', async () => {
      await run(`$('.ov-toggle', ${card('smp_0')}).click()`);
      await until(`$('.ov-card[data-uid="smp_0"][data-open] [data-fig-id="ang-dep"] svg')`, 'opened figures');
      await sleep(200);
      await shot('open-figures');
      const seen = await run(`const c = ${card('smp_0')};
        const blockVal = $('.ov-angle-block', c).value;
        const angBtns = $$('.ov-ang-harmonic-btn', c).map((b) => b.dataset.harmonic);
        $('.ov-ang-harmonic-btn[data-harmonic="2"]', c).click();
        await new Promise((r) => setTimeout(r, 80));
        const inferredBefore = $('[data-fig-id="ang-dep"] .slcf-inferred', c) ? 1 : 0;
        $('.ov-infer-local', c).click();
        await new Promise((r) => setTimeout(r, 80));
        const inferredAfter = $$('[data-fig-id="ang-dep"] .slcf-inferred', c).length;
        const vtBtns = $$('.ov-vt-mode-btn', c).map((b) => b.dataset.vtMode);
        $('.ov-vt-mode-btn[data-vt-mode="hc"]', c).click();
        await new Promise((r) => setTimeout(r, 80));
        const hcLabel = $('[data-fig-id="temp-vt"] svg', c)?.textContent ?? '';
        $('.ov-drawer-notes', c).click();
        await new Promise((r) => setTimeout(r, 100));
        const provText = $$('.result-slot-provenance', c).map((n) => n.innerText.replace(/\\s+/g, ' ').trim());
        return { blockVal, angBtns, inferredBefore, inferredAfter, vtBtns, hcLabel, provText };`);
      assert.match(seen.blockVal, /^70\|/, 'default opened T follows Library active 70 K');
      assert.deepEqual(seen.angBtns, ['1', '2', '3']);
      assert.equal(seen.inferredBefore, 0);
      assert.ok(seen.inferredAfter > 0, 'local inferred half draws dashed opposite points');
      assert.deepEqual(seen.vtBtns, ['1w', '3w', 'hc']);
      assert.match(seen.hcLabel, /Hc|mT|T/, 'R_AHE vs T switches to Hc');
      assert.ok(seen.provText.some((t) => /Entered by hand/.test(t)), '#926 handEntered provenance');
      assert.ok(seen.provText.some((t) => /HFE.*3ω X.*algorithm 2/.test(t) && /dst_abc r1/.test(t) && /Confirmed saturation window/.test(t)), '#926 computed + sources + confirmation provenance');
      assert.ok(seen.provText.some((t) => /Method unknown/.test(t)), '#926 unknown method provenance');
    });
    await shot('open');
    await run(`$('.ov-toggle', ${card('smp_0')}).click()`);

    await check('Opened 3ω-only sample resolves R_AHE vs T to available mode instead of staying on 1ω', async () => {
      await run(`$('.ov-toggle', ${card('smp_8')}).click()`);
      await until(`Boolean($('.ov-card[data-uid="smp_8"][data-open] [data-fig-id="temp-vt"] svg'))`, 'smp_8 R_AHE vs T svg');
      const seen = await run(`const c = ${card('smp_8')};
        return {
          pressed: $('.ov-vt-mode-btn[aria-pressed="true"]', c)?.dataset.vtMode ?? null,
          btn1Disabled: Boolean($('.ov-vt-mode-btn[data-vt-mode="1w"]', c)?.disabled),
          svgText: $('[data-fig-id="temp-vt"] svg', c)?.textContent ?? '',
        }`);
      assert.equal(seen.btn1Disabled, true);
      assert.equal(seen.pressed, '3w', 'vtMode falls back to 3w when 1w is absent');
      assert.match(seen.svgText, /3ω/);
      await run(`$('.ov-toggle', ${card('smp_8')}).click()`);
    });

    await check('Unplaced loops section lists loops with missing labels and reasons', async () => {
      const seen = await run(`return { hidden: $('#ov-unplaced').hidden, text: $('#ov-unplaced').textContent }`);
      assert.equal(seen.hidden, false);
      assert.match(seen.text, /1 not placed/);
      assert.match(seen.text, /harmonic not known/);
    });

    await check('⋯ overflow menu toggles Pause and Add angles via starSet ops', async () => {
      await run(`$('[data-view="list"]').click()`);
      await sleep(100);
      await run(`$('.ov-more-btn', ${card('smp_3')}).click(); $('.ov-more-menu [data-flag="needAngles"]', ${card('smp_3')}).click();`);
      for (let i = 0; i < 40 && !ops.some((o) => o.target.sample_uid === 'smp_3' && 'needAngles' in o.payload); i += 1) await sleep(50);
      assert.ok(ops.some((o) => o.kind === 'starSet' && o.target.sample_uid === 'smp_3' && o.payload.needAngles === true));
      await run(`$('.ov-more-btn', ${card('smp_4')}).click(); $('.ov-more-menu [data-flag="paused"]', ${card('smp_4')}).click();`);
      for (let i = 0; i < 40 && !ops.some((o) => o.target.sample_uid === 'smp_4' && 'paused' in o.payload); i += 1) await sleep(50);
      assert.ok(ops.some((o) => o.kind === 'starSet' && o.target.sample_uid === 'smp_4' && o.payload.paused === true));
      assert.equal(await run(`return ${card('smp_4')}.hidden`), true, 'newly paused sample hides immediately');
    });

    await check('Compare excludes trashed & paused and labels pulses honestly', async () => {
      await run(`$('[data-view="compare"]').click()`);
      await sleep(150);
      const seen = await run(`return {
        active: $('[data-view="compare"]').getAttribute('aria-pressed'),
        labels: $$('#compare-controls .compare-checkbox span').map((n) => n.textContent),
        status: $('#compare-scan-status').textContent,
      }`);
      assert.equal(seen.active, 'true');
      assert.ok(seen.labels.includes('Growth Pulses'), 'pulses label comes from Growth tag dictionary, not Thickness');
      assert.ok(!seen.labels.includes('Thickness'));
      assert.doesNotMatch(seen.status, /26 matched|27 matched/);
      await shot('compare');
      await run(`$('[data-view="list"]').click()`);
    });

    await check('Direct link to a trashed sample shows clear Trash notice instead of blank (#947)', async () => {
      await send('Page.navigate', { url: `${base}/index.html?sample=${encodeURIComponent('T1||A|001')}` }, sessionId);
      await until(`!$('#ov-trashed-notice').hidden`, 'trashed sample notice');
      const notice = await run(`return $('#ov-trashed-notice').innerText`);
      assert.match(notice, /T1 - STO\(001\).*Trash/i);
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
