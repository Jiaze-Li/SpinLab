// Synthetic browser suite for the v2 Web Library overview page at desktop and phone widths.
//   node scripts/tests/overview_browser.mjs <WebLibraryTemplate dir> <captures dir>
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

const makeLoop = (hMax = 2, n = 16, amp = 0.2) => {
  const x = [], y = [];
  for (let i = 0; i <= n; i++) { const h = -hMax + (2 * hMax * i) / n; x.push(h); y.push(amp * Math.tanh(h / 0.3)); }
  for (let i = n; i >= 0; i--) { const h = -hMax + (2 * hMax * i) / n; x.push(h); y.push(amp * Math.tanh((h + 0.1) / 0.3)); }
  return { x, y };
};

const curvesByUid = new Map();
function addLoop(uid, source, harmonic, angle, temperatureK, deltaR = 1) {
  const id = `${source}/0`;
  if (!curvesByUid.has(uid)) curvesByUid.set(uid, {});
  curvesByUid.get(uid)[id] = makeLoop(2, 16, 0.25);
  return {
    id, harmonic, component: harmonic === 2 ? 'y' : 'x', device: `${angle}deg`,
    temperatureK, currentMA: 1, deltaR, unit: 'Ω', ratio: 40, centre: 0,
    measuredAt: '2026-03-01T00:00:00Z', file: `${source}.lvm`, review: [], origins: { device: 'fileName' },
  };
}
function addSeries(uid, id, extra) {
  if (!curvesByUid.has(uid)) curvesByUid.set(uid, {});
  curvesByUid.get(uid)[id] = extra.test === 'RT'
    ? { x: [10, 100, 300], y: [50, 70, 120] }
    : extra.test === 'rotation'
      ? { x: [0, 90, 180, 270, 360], y: [10, 12, 10, 8, 10] }
      : makeLoop(2, 16, 0.2);
  return { id, review: [], origins: {}, ...extra };
}

const makeSample = (uid, id, name, material, orient, temps, tests, newest = '2026-03-01T00:00:00Z') => {
  const loops = [];
  const series = [];
  for (const t of temps) {
    for (const ang of [0, 30, 60]) {
      for (const h of [1, 3]) {
        const l = addLoop(uid, `${uid}_${t}_${ang}_${h}`, h, ang, t, h === 1 ? 1 : 0.2);
        loops.push(l);
        series.push({ ...l, test: 'AHE', xQuantity: 'field', signal: `${h}w ${l.component}` });
      }
    }
  }
  if (tests.RT) series.push(addSeries(uid, `${uid}_rt/0`, { test: 'RT', xQuantity: 'temperature', signal: 'Rxx', device: 'wafer' }));
  if (tests.rotation) {
    series.push(addSeries(uid, `${uid}_rxx_4/0`, { test: 'rotation', xQuantity: 'angle', geometry: 'rxx', signal: 'Rxx', temperatureK: 50, fieldT: 4.0000125, plane: 'XY' }));
    series.push(addSeries(uid, `${uid}_rxy_4/0`, { test: 'rotation', xQuantity: 'angle', geometry: 'rxy', signal: 'Rxy', temperatureK: 50, fieldT: 4.0000125, plane: 'XY' }));
    series.push(addSeries(uid, `${uid}_rxx/0`, { test: 'rotation', xQuantity: 'angle', geometry: 'rxx', signal: 'Rxx', temperatureK: 50, fieldT: 8.0000296875, plane: 'XY' }));
    series.push(addSeries(uid, `${uid}_rxy/0`, { test: 'rotation', xQuantity: 'angle', geometry: 'rxy', signal: 'Rxy', temperatureK: 50, fieldT: 8.0000296875, plane: 'XY' }));
  }
  return {
    uid, id, name, batch: id.split('|')[0], loops, series, tests, newest, stamp: uid,
    _meta: { material, orient },
  };
};

const makeMultiFreqSample = () => {
  const uid = 'smp_freq';
  const id = 'SF1||SRO|001';
  const name = 'SF1 - MultiFreq';
  const loops = [];
  const series = [];
  const conditionGroups = [];
  const freqs = [
    { groupID: 'g_0', excitationGroupID: 'ex_0', temperatureK: 50, frequencyHz: 13.7, amp: 0.25, deltaR: 1.0, spread: 0.1, angles: [0, 30, 60], hcByAngle: { 0: 0.12, 30: 0.15, 60: 0.15 } },
    { groupID: 'g_1', excitationGroupID: 'ex_1', temperatureK: 50, frequencyHz: 137, amp: 0.9, deltaR: 4.5, spread: 0.6, angles: [30, 60], hcByAngle: { 30: 0.45, 60: 0.45 } },
    { groupID: 'g_2', excitationGroupID: 'ex_0', temperatureK: 100, frequencyHz: 13.7, amp: 0.2, deltaR: 0.8, spread: 0.05, angles: [0, 30, 60], hcByAngle: { 0: 0.08, 30: 0.10, 60: 0.10 } },
    { groupID: 'g_3', excitationGroupID: 'ex_1', temperatureK: 100, frequencyHz: 137, amp: 0.7, deltaR: 3.2, spread: 0.5, angles: [30, 60], hcByAngle: { 30: 0.30, 60: 0.30 } },
  ];
  for (const g of freqs) {
    conditionGroups.push({
      groupID: g.groupID,
      excitationGroupID: g.excitationGroupID,
      temperatureK: g.temperatureK,
      currentMA: 1,
      frequencyHz: g.frequencyHz,
      harmonics: { '1': { harmonic: 1, unit: 'Ω', spread: g.spread } },
    });
    for (const ang of g.angles) {
      const srcId = `${uid}_${g.groupID}_${ang}_1`;
      const l = addLoop(uid, srcId, 1, ang, g.temperatureK, g.deltaR * (ang === 0 ? 1 : 0.8));
      l.frequencyHz = g.frequencyHz;
      l.hcT = g.hcByAngle[ang];
      l.conditionGroupID = g.groupID;
      l.excitationGroupID = g.excitationGroupID;
      curvesByUid.get(uid)[l.id] = makeLoop(2, 16, g.amp);
      loops.push(l);
      series.push({ ...l, test: 'AHE', xQuantity: 'field', signal: '1w x' });
    }
  }
  return {
    uid, id, name, batch: 'SF1', loops, series, conditionGroups, tests: { AHE: 10 }, newest: '2026-06-01T00:00:00Z', stamp: uid,
    _meta: { material: 'SRO', orient: 'STO(001)' },
  };
};

const samples = [
  makeSample('smp_a1', 'S1||SRO|111', 'S1 - SRO(111)', 'SRO', 'STO(111)', [10, 25, 50], { AHE: 18, RT: 1, rotation: 2 }, '2026-05-01T00:00:00Z'),
  makeSample('smp_a2', 'S2||SRO|001', 'S2 - SRO(001)', 'SRO', 'STO(001)', [50], { AHE: 6 }, '2026-04-01T00:00:00Z'),
  makeSample('smp_a3', 'S3||LNO|001', 'S3 - LNO(001)', 'LNO', 'STO(001)', [], { RT: 1, AFM: 1 }, '2026-03-15T00:00:00Z'),
  makeSample('smp_a4', 'S4||LNO|001', 'S4 - LNO(001)', 'LNO', 'STO(001)', [], { AFM: 1 }, '2026-03-10T00:00:00Z'),
  makeMultiFreqSample(),
];

const libraryPayload = {
  layoutVersion: 2,
  libraryId: 'lib_test',
  batches: [],
  filters: { batchIds: ['S1', 'S2', 'S3', 'S4'] },
  sourceSummary: { sampleCount: samples.length },
  growth: {
    schema: 'spinlab.growth/v1',
    growths: samples.map((s, i) => ({
      id: `grw_${i}`, batchId: s.batch, order: 1, typeLabel: 'PLD',
      participants: [{ uid: s.uid }],
      parameters: [
        { tag: 'material', label: 'Material', value: s._meta.material, display: s._meta.material },
        { tag: 'growthTemperature', label: 'Temperature', value: 700, display: '700 °C' },
        { tag: 'oxygenPressure', label: 'Oxygen Pressure', value: 20, display: '20 mTorr' },
        { tag: 'frontEnergy', label: 'Laser Energy', value: 100, display: '100 mJ' },
        { tag: 'growthPulseCount', label: 'Pulses', value: 600, display: '600 p' },
      ],
    })),
  },
  samples: samples.map((s) => ({
    id: s.id, sampleUID: s.uid, displayName: s.name, batchId: s.batch,
    substrateDisplay: s._meta.orient, substrateRaw: s._meta.orient,
    metadata: {}, orderedMetadata: [], numericTags: [], numericDisplay: {},
    substrateTokens: [], results: [], notes: '', rawPlotCount: 4,
  })),
};

const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'application/javascript', '.css': 'text/css' };
const server = http.createServer((req, res) => {
  const path = decodeURIComponent(new URL(req.url, 'http://127.0.0.1').pathname);
  const json = (v) => { res.writeHead(200, { 'Content-Type': 'application/json' }); res.end(JSON.stringify(v)); };
  if (path === '/raw-plots/overview.json') {
    const clean = samples.map(({ _meta, ...rest }) => rest);
    return json({ schema: 'spinlab.raw-plot-overview/v1', libraryId: 'lib_test', samples: clean });
  }
  if (path === '/data/export_report.json') return json({ exportedAt: '2026-05-01T00:00:00Z' });
  if (path === '/data/library.json') return json(libraryPayload);
  const cMatch = /^\/raw-plots\/curves\/([^/]+)\.json$/.exec(path);
  if (cMatch) return json({ schema: 'spinlab.raw-plot-curves/v1', sampleUID: cMatch[1], curves: curvesByUid.get(cMatch[1]) ?? {} });
  if (path.startsWith('/raw-plots/samples/')) return json({ plots: [{ id: 'afm/0', test: 'AFM', method: 'AFM', signal: 'Height', image: 'images/a.png', temperatureK: null, device: 'wafer', file: 'afm.ibw', review: [] }] });
  if (path.startsWith('/raw-plots/images/')) { res.writeHead(200, { 'Content-Type': 'image/png' }); res.end(Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==', 'base64')); return; }
  const file = join(template, path.slice(1));
  if (!MIME[extname(path)] || !existsSync(file)) { res.writeHead(404); res.end(); return; }
  res.writeHead(200, { 'Content-Type': MIME[extname(path)] });
  res.end(readFileSync(file, 'utf8').replaceAll('__ASSET_VERSION__', 'test'));
});
await new Promise((done) => server.listen(0, '127.0.0.1', done));
const base = `http://127.0.0.1:${server.address().port}`;
const { chrome, wsUrl, output } = await startChrome(chromePath, mkdtempSync(join(tmpdir(), 'spinlab-overview-v2-')));
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const pending = new Map();
const pageErrors = [];
let nextId = 1, ws;
const send = (method, params = {}, sessionId) => new Promise((done, fail) => {
  const id = nextId++;
  const timer = setTimeout(() => fail(new Error(`${method} timeout. ${output()}`)), 20000);
  pending.set(id, (msg) => { clearTimeout(timer); if (msg.error) fail(new Error(msg.error.message)); else done(msg.result); });
  ws.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
});

try {
  ws = new WebSocket(wsUrl);
  await new Promise((done, fail) => { ws.onopen = done; ws.onerror = fail; });
  ws.onmessage = ({ data }) => {
    const msg = JSON.parse(data);
    if (msg.method === 'Runtime.exceptionThrown') pageErrors.push(msg.params.exceptionDetails?.exception?.description ?? msg.params.exceptionDetails?.text ?? 'exception');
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
      if (out.exceptionDetails) throw new Error(out.exceptionDetails.exception?.description ?? out.exceptionDetails.text);
      return out.result.value;
    };
    const until = async (cond, label) => {
      for (const end = Date.now() + 15000; Date.now() < end; await sleep(40)) if (await run(`return Boolean(${cond})`).catch(() => false)) return;
      throw new Error(`${size.name}: timed out waiting for ${label}`);
    };
    const check = async (label, fn) => {
      try { await fn(); console.log(`ok   ${size.name}: ${label}`); }
      catch (err) { process.exitCode = 1; console.log(`FAIL ${size.name}: ${label}\n     ${err.message}`); }
    };

    await send('Page.navigate', { url: `${base}/index.html?view=library` }, sessionId);
    await until(`$$('.ov-card').length === 5`, 'all 5 sample cards');

    await check('loads list view with all 5 samples', async () => {
      const count = await run(`return $$('.ov-card:not([hidden])').length`);
      assert.equal(count, 5);
    });
    await check('no duplicate #ov-filter-tests inside Filters panel', async () => {
      assert.equal(await run(`return Boolean($('#ov-filter-tests'))`), false);
    });
    await check('switch to Scan by plot view', async () => {
      await run(`$('#library-mode-tabs button[data-view="scan"]').click();`);
      await until(`!$('#ov-scan-bar').hidden`, 'scan bar visible');
      assert.equal(await run(`return $('#ov-scan-bar').hidden`), false);
    });
    await check('global temperature pill bar removed and all AHE samples shown', async () => {
      const r = await run(`return {
        hasTempTabs: Boolean($('#ov-temp-tabs')),
        unitVisible: !$('#ov-unit-note').hidden && getComputedStyle($('#ov-unit-note')).display !== 'none',
        vis: $$('.ov-card:not([hidden])').length,
        empty: $$('.ov-card:not([hidden]) .ov-empty-frame, .ov-card:not([hidden]) .ov-missing').length,
        count: $('#ov-count').textContent,
        overflow: document.documentElement.scrollWidth - window.innerWidth,
      };`);
      assert.equal(r.hasTempTabs, false);
      assert.equal(r.unitVisible, true);
      assert.equal(r.vis, 3);
      assert.equal(r.empty, 0);
      assert.equal(r.count, '3 / 5 samples with AHE');
      assert.ok(r.overflow <= 0, `horizontal overflow in AHE scan: ${r.overflow}px`);
    });
    await check('per-card temp pills switch only the clicked card and feed the lightbox', async () => {
      const before = await run(`
        const c1 = $('.ov-card[data-uid="smp_a1"]');
        const c2 = $('.ov-card[data-uid="smp_a2"]');
        return {
          c1Btns: $$('button.ov-card-temp', c1).map(b => [b.textContent.trim(), b.getAttribute('aria-pressed')]),
          c2Btns: $$('button.ov-card-temp', c2).length,
          c2Single: $('.ov-card-temp-single', c2)?.textContent.trim() || '',
          c2Temp: $('.ov-block', c2)?.dataset.temperature || '',
        };
      `);
      assert.deepEqual(before.c1Btns, [['10 K', 'true'], ['25 K', 'false'], ['50 K', 'false']]);
      assert.equal(before.c2Btns, 0);
      assert.equal(before.c2Single, '50 K');
      assert.equal(before.c2Temp, '50');
      await run(`$('.ov-card[data-uid="smp_a1"] button.ov-card-temp[data-card-temp="25"]').click();`);
      await sleep(100);
      const after = await run(`
        const c1 = $('.ov-card[data-uid="smp_a1"]');
        const c2 = $('.ov-card[data-uid="smp_a2"]');
        return {
          c1Active: $('button.ov-card-temp[aria-pressed="true"]', c1)?.textContent.trim() || '',
          c1Temp: $('.ov-block', c1)?.dataset.temperature || '',
          c2Temp: $('.ov-block', c2)?.dataset.temperature || '',
        };
      `);
      assert.equal(after.c1Active, '25 K');
      assert.equal(after.c1Temp, '25');
      assert.equal(after.c2Temp, '50');
      await run(`$('.ov-card[data-uid="smp_a1"] .ov-enlarge').click();`);
      await until(`$('#ov-large').open`, 'large plot dialog open');
      const title = await run(`return $('#ov-large-title').textContent`);
      assert.match(title, /25 K/);
      await run(`$('#ov-large .ov-close').click();`);
      assert.equal(await run(`return $('#ov-large').open`), false);
    });
    await check('scan card header displays 4 growth fields and separated actions', async () => {
      const h = await run(`const hd = $('.ov-card:not([hidden]) .ov-scan-head'); return { growth: $('.ov-scan-growth', hd)?.textContent || '', actions: Boolean($('.ov-scan-actions', hd)) };`);
      assert.match(h.growth, /700/);
      assert.match(h.growth, /20/);
      assert.match(h.growth, /100/);
      assert.match(h.growth, /600/);
      assert.equal(h.actions, true);
    });
    await check('R-T scan view hides unit note via computed display none', async () => {
      await run(`$('#ov-tests button[data-test="RT"]').click();`);
      await sleep(100);
      const r = await run(`return { display: getComputedStyle($('#ov-unit-note')).display, hidden: $('#ov-unit-note').hidden };`);
      assert.equal(r.hidden, true);
      assert.equal(r.display, 'none');
    });
    await check('R-T scan view renders zero empty cards and coverage count', async () => {
      const r = await run(`return { vis: $$('.ov-card:not([hidden])').length, empty: $$('.ov-card:not([hidden]) .ov-empty-frame, .ov-card:not([hidden]) .ov-missing').length, count: $('#ov-count').textContent };`);
      assert.equal(r.vis, 2);
      assert.equal(r.empty, 0);
      assert.equal(r.count, '2 / 5 samples with R–T');
    });
    await check('Scan by plot Rotation renders side-by-side Rxx/Rxy and hides plane tabs when only XY exists', async () => {
      await run(`$('#ov-tests button[data-test="rotation"]').click();`);
      await until(`$('.ov-card:not([hidden]) .ov-scan-rot [data-rot-panel="rxx"] svg')`, 'Rotation side-by-side SVG');
      const info = await run(`
        const card = $('.ov-card:not([hidden])');
        const rxx = $('[data-rot-panel="rxx"]', card).getBoundingClientRect();
        const rxy = $('[data-rot-panel="rxy"]', card).getBoundingClientRect();
        return {
          planeHidden: $('#ov-plane-tabs').hidden,
          planeDisplay: getComputedStyle($('#ov-plane-tabs')).display,
          sideBySide: rxx.right <= rxy.left + 2 && Math.abs(rxx.top - rxy.top) < 8,
          foot: $('.ov-scan-rot-foot', card)?.textContent || '',
          titles: $$('.ov-scan-rot .ov-panel-title', card).map(el => el.textContent.trim()),
        };
      `);
      assert.equal(info.planeHidden, true);
      assert.equal(info.planeDisplay, 'none');
      assert.equal(info.sideBySide, true, 'Rxx and Rxy must sit side by side in Scan by plot');
      assert.deepEqual(info.titles, ['Rxx', 'Rxy']);
      assert.match(info.foot, /50 K · 4 T–8 T/);
    });
    await check('AFM scan view keeps unit note hidden', async () => {
      await run(`$('#ov-tests button[data-test="AFM"]').click();`);
      await sleep(100);
      assert.equal(await run(`return getComputedStyle($('#ov-unit-note')).display`), 'none');
    });
    await check('cascading niche material LNO converges orientations and tests', async () => {
      await run(`const m = $('#ov-material'); m.value = 'LNO'; m.dispatchEvent(new Event('change', { bubbles: true }));`);
      await sleep(100);
      const r = await run(`return { orients: $$('#ov-orientations button').map(b => b.textContent.trim()), tests: $$('#ov-tests button').map(b => b.textContent.replace(/\\s+/g, ' ').trim()) };`);
      assert.deepEqual(r.orients, ['All', 'STO(001)']);
      assert.deepEqual(r.tests, ['R–T 1', 'AFM 2']);
    });
    await check('resetting material restores SRO and XY Rotation opens lightbox', async () => {
      await run(`const m = $('#ov-material'); m.value = 'all'; m.dispatchEvent(new Event('change', { bubbles: true }));`);
      await sleep(100);
      await run(`$('.ov-card[data-uid="smp_a1"] .ov-toggle').click();`);
      await until(`$('.ov-card[data-uid="smp_a1"][data-open] [data-fig-id="rot"] svg')`, 'XY Rotation SVG');
      const rotText = await run(`return $('[data-fig-id="rot"] svg').textContent`);
      assert.ok(rotText.includes('8 T'));
      assert.ok(!/8\.0000/.test(rotText));
      await run(`$('[data-fig-id="rot"] .ov-fig-box').click();`);
      await until(`$('#ov-fig-lightbox').open`, 'lightbox open');
      assert.equal(await run(`return $('#ov-fig-lightbox').open`), true);
      await run(`$('#ov-fig-lightbox .ov-fig-lb-close').click();`);
      assert.equal(await run(`return $('#ov-fig-lightbox').open`), false);
    });
    await check('list view renders aligned rows cleanly without overflow', async () => {
      await run(`$('#library-mode-tabs button[data-view="list"]').click();`);
      await sleep(100);
      assert.equal(await run(`return $$('.ov-card:not([hidden])').length`), 5);
      const overflow = await run(`return document.documentElement.scrollWidth - window.innerWidth`);
      assert.ok(overflow <= 0, `horizontal overflow: ${overflow}px`);
    });
    await check('simplified controls: 2 modes, Filter popover, + New sample menu, and >=14px typography', async () => {
      const state = await run(`
        const tabs = $$('#library-mode-tabs button').map(b => b.textContent.trim());
        const hasCompare = Boolean($('[data-view="compare"]'));
        const hasWorkspace = Boolean($('.workspace'));
        const links = $$('#ov-new-sample-menu a').map(a => a.getAttribute('href'));
        const minFont = Math.min(...$$('.ov-bar button, .ov-bar input, #ov-count, .ov-row-name, .ov-row-growth span, .ov-row-coverage')
          .filter(el => getComputedStyle(el).display !== 'none' && el.getBoundingClientRect().width > 0)
          .map(el => parseFloat(getComputedStyle(el).fontSize)));
        $('#ov-new-sample-toggle').click();
        const menuOpen = !$('#ov-new-sample-menu').hidden;
        $('#ov-new-sample-toggle').click();
        $('#ov-filters-toggle').click();
        const filterOpen = !$('#ov-filters-panel').hidden;
        const filterHasControls = Boolean($('#ov-filters-panel #ov-material') && $('#ov-filters-panel #ov-orientations') && $('#ov-filters-panel #ov-sort'));
        $('#ov-filters-toggle').click();
        return { tabs, hasCompare, hasWorkspace, links, minFont, menuOpen, filterOpen, filterHasControls };
      `);
      assert.deepEqual(state.tabs, ['List', 'Plots']);
      assert.equal(state.hasCompare, false);
      assert.equal(state.hasWorkspace, false);
      assert.deepEqual(state.links, ['./new-sample.html', './growth.html']);
      assert.equal(state.menuOpen, true);
      assert.equal(state.filterOpen, true);
      assert.equal(state.filterHasControls, true);
      assert.ok(state.minFont >= 14, `expected >=14px font size, got ${state.minFont}px`);
    });
    await check('multi-frequency switch avoids silent fallback when 0deg lacks 137 Hz and allows explicit device switch', async () => {
      await run(`$('.ov-card[data-uid="smp_freq"] .ov-toggle').click();`);
      await until(`$('.ov-card[data-uid="smp_freq"][data-open] [data-fig-id="ang-1"] svg')`, 'multi-freq ang-1 SVG');
      await until(`$('.ov-card[data-uid="smp_freq"][data-open] [data-fig-id="temp-stack"] svg')`, 'multi-freq temp-stack SVG');
      await until(`$('.ov-card[data-uid="smp_freq"][data-open] [data-fig-id="temp-vt"] svg')`, 'multi-freq temp-vt SVG');

      // 1. Initial 13.7 Hz (g:g_0) on default 0deg
      const before = await run(`
        const card = $('.ov-card[data-uid="smp_freq"]');
        const sel = $('.ov-angle-block', card);
        return {
          options: [...sel.options].map(o => [o.value, o.textContent.trim()]),
          selected: sel.value,
          device: $('.ov-temp-device', card).value,
          angIds: $$('[data-fig-id="ang-1"] path[data-id]', card).map(p => p.getAttribute('data-id')),
          tempIds: $$('[data-fig-id="temp-stack"] path[data-id]', card).map(p => p.getAttribute('data-id')),
          vtText: $('[data-fig-id="temp-vt"] svg', card).textContent,
        };
      `);
      assert.ok(before.options.some(([v, t]) => v === 'g:g_0' && t.includes('13.7 Hz')), JSON.stringify(before.options));
      assert.ok(before.options.some(([v, t]) => v === 'g:g_1' && t.includes('137 Hz')), JSON.stringify(before.options));
      assert.equal(before.selected, 'g:g_0');
      assert.equal(before.device, '0deg');
      assert.equal(before.angIds.length, 3);
      assert.ok(before.angIds.every(id => id.includes('_g_0_')), JSON.stringify(before.angIds));
      assert.ok(before.tempIds.length === 2 && before.tempIds.every(id => id.includes('_g_0_0_') || id.includes('_g_2_0_')), JSON.stringify(before.tempIds));
      assert.match(before.vtText, /1ω R_AHE/);

      await run(`$('.ov-card[data-uid="smp_freq"] .ov-vt-mode-btn[data-vt-mode="hc"]').click();`);
      await until(`$('.ov-card[data-uid="smp_freq"] [data-fig-id="temp-vt"] svg')?.textContent.includes('Hc (mT)')`, 'initial Hc SVG');
      await run(`$('.ov-card[data-uid="smp_freq"] [data-fig-id="temp-vt"] .ov-fig-box').click();`);
      await until(`$('#ov-fig-lightbox').open`, 'initial Hc lightbox open');
      const initHcTitle = await run(`return $('#ov-fig-lightbox-title').textContent`);
      assert.match(initHcTitle, /Hc \(mT\)/);
      assert.match(initHcTitle, /0deg/);
      assert.match(initHcTitle, /13\.7 Hz/);
      await run(`$('#ov-fig-lightbox .ov-fig-lb-close').click();`);
      assert.equal(await run(`return $('#ov-fig-lightbox').open`), false);

      // 2. Switch to 137 Hz (g:g_1) while staying on 0deg -> explicit empty state, no silent fallback
      await run(`
        const sel = $('.ov-card[data-uid="smp_freq"] .ov-angle-block');
        sel.value = 'g:g_1';
        sel.dispatchEvent(new Event('change', { bubbles: true }));
      `);
      await until(`$('.ov-card[data-uid="smp_freq"] [data-fig-id="ang-1"] path[data-id*="g_1"]')`, '137 Hz ang-1 curve');
      await until(`$('.ov-card[data-uid="smp_freq"] [data-fig-id="temp-stack"] .ov-fig-empty')`, 'temp-stack empty state');
      await until(`$('.ov-card[data-uid="smp_freq"] [data-fig-id="temp-vt"] .ov-fig-empty')`, 'temp-vt empty state');
      const missingState = await run(`
        const card = $('.ov-card[data-uid="smp_freq"]');
        const stack = $('[data-fig-id="temp-stack"]', card);
        const vt = $('[data-fig-id="temp-vt"]', card);
        return {
          selected: $('.ov-angle-block', card).value,
          blockKey: $('.ov-angle-sec', card).dataset.blockKey,
          angIds: $$('[data-fig-id="ang-1"] path[data-id]', card).map(p => p.getAttribute('data-id')),
          stackHidden: stack.hidden,
          deviceVisible: !$('.ov-temp-device', stack).hidden,
          deviceValue: $('.ov-temp-device', stack).value,
          stackSvgCount: $$('svg', stack).length,
          stackPathCount: $$('path[data-id]', stack).length,
          stackEmptyAttr: $('.ov-fig-box', stack).dataset.empty,
          stackEmptyText: $('.ov-fig-empty', stack)?.textContent || '',
          vtHidden: vt.hidden,
          vtDisabled: $$('.ov-vt-mode-btn', vt).map(b => [b.dataset.vtMode, b.disabled]),
          vtSvgCount: $$('svg', vt).length,
          vtEmptyAttr: $('.ov-fig-box', vt).dataset.empty,
          vtEmptyText: $('.ov-fig-empty', vt)?.textContent || '',
        };
      `);
      assert.equal(missingState.selected, 'g:g_1');
      assert.equal(missingState.blockKey, 'g:g_1');
      assert.equal(missingState.angIds.length, 2);
      assert.ok(missingState.angIds.every(id => id.includes('_g_1_')), JSON.stringify(missingState.angIds));
      assert.ok(missingState.angIds.every(id => !id.includes('_g_0_')), JSON.stringify(missingState.angIds));
      assert.equal(missingState.stackHidden, false);
      assert.equal(missingState.deviceVisible, true);
      assert.equal(missingState.deviceValue, '0deg');
      assert.equal(missingState.stackSvgCount, 0);
      assert.equal(missingState.stackPathCount, 0);
      assert.equal(missingState.stackEmptyAttr, 'true');
      assert.match(missingState.stackEmptyText, /Not measured/);
      assert.match(missingState.stackEmptyText, /0deg/);
      assert.match(missingState.stackEmptyText, /137 Hz/);
      assert.equal(missingState.vtHidden, false);
      assert.deepEqual(missingState.vtDisabled, [['1w', true], ['3w', true], ['hc', true]]);
      assert.equal(missingState.vtSvgCount, 0);
      assert.equal(missingState.vtEmptyAttr, 'true');
      assert.match(missingState.vtEmptyText, /Not measured/);
      assert.match(missingState.vtEmptyText, /0deg/);
      assert.match(missingState.vtEmptyText, /137 Hz/);

      await run(`$('.ov-card[data-uid="smp_freq"] [data-fig-id="temp-stack"] .ov-fig-box').click();`);
      assert.equal(await run(`return $('#ov-fig-lightbox').open`), false);
      await run(`$('.ov-card[data-uid="smp_freq"] [data-fig-id="temp-vt"] .ov-fig-box').click();`);
      assert.equal(await run(`return $('#ov-fig-lightbox').open`), false);

      // 3. Switch device to 30deg (staying on 137 Hz) -> renders 137 Hz stack, Hc, 1ω and lightboxes
      await run(`
        const dsel = $('.ov-card[data-uid="smp_freq"] .ov-temp-device');
        dsel.value = '30deg';
        dsel.dispatchEvent(new Event('change', { bubbles: true }));
      `);
      await until(`$('.ov-card[data-uid="smp_freq"] [data-fig-id="temp-stack"] path[data-id*="g_1_30"]')`, '30deg 137 Hz temp-stack curve');
      await until(`$('.ov-card[data-uid="smp_freq"] [data-fig-id="temp-vt"] svg')?.textContent.includes('Hc (mT)')`, '30deg 137 Hz Hc SVG');
      const dev30 = await run(`
        const card = $('.ov-card[data-uid="smp_freq"]');
        return {
          tempIds: $$('[data-fig-id="temp-stack"] path[data-id]', card).map(p => p.getAttribute('data-id')),
          hcSvgText: $('[data-fig-id="temp-vt"] svg', card).textContent,
        };
      `);
      assert.ok(dev30.tempIds.length === 2 && dev30.tempIds.every(id => id.includes('_g_1_30_1') || id.includes('_g_3_30_1')), JSON.stringify(dev30.tempIds));
      assert.ok(dev30.tempIds.every(id => !id.includes('_g_0_') && !id.includes('_g_2_')), JSON.stringify(dev30.tempIds));
      assert.match(dev30.hcSvgText, /Hc \(mT\)/);
      assert.match(dev30.hcSvgText, /450/);
      assert.doesNotMatch(dev30.hcSvgText, /\b120\b|\b150\b/);

      await run(`$('.ov-card[data-uid="smp_freq"] [data-fig-id="temp-stack"] .ov-fig-box').click();`);
      await until(`$('#ov-fig-lightbox').open`, '30deg 137 Hz stack lightbox open');
      const stackLb = await run(`return { title: $('#ov-fig-lightbox-title').textContent, ids: $$('#ov-fig-lightbox path[data-id]').map(p => p.getAttribute('data-id')) }`);
      assert.match(stackLb.title, /30deg/);
      assert.match(stackLb.title, /137 Hz/);
      assert.ok(stackLb.ids.length === 2 && stackLb.ids.every(id => id.includes('_g_1_30_1') || id.includes('_g_3_30_1')), JSON.stringify(stackLb.ids));
      await run(`$('#ov-fig-lightbox .ov-fig-lb-close').click();`);

      await run(`$('.ov-card[data-uid="smp_freq"] [data-fig-id="temp-vt"] .ov-fig-box').click();`);
      await until(`$('#ov-fig-lightbox').open`, '30deg 137 Hz Hc lightbox open');
      const hcLbTitle = await run(`return $('#ov-fig-lightbox-title').textContent`);
      assert.match(hcLbTitle, /Hc \(mT\)/);
      assert.match(hcLbTitle, /30deg/);
      assert.match(hcLbTitle, /137 Hz/);
      await run(`$('#ov-fig-lightbox .ov-fig-lb-close').click();`);

      await run(`$('.ov-card[data-uid="smp_freq"] .ov-vt-mode-btn[data-vt-mode="1w"]').click();`);
      await until(`$('.ov-card[data-uid="smp_freq"] [data-fig-id="temp-vt"] svg')?.textContent.includes('1ω R_AHE')`, '30deg 137 Hz 1ω SVG');
      await run(`$('.ov-card[data-uid="smp_freq"] [data-fig-id="temp-vt"] .ov-fig-box').click();`);
      await until(`$('#ov-fig-lightbox').open`, '30deg 137 Hz 1ω lightbox open');
      const w1LbTitle = await run(`return $('#ov-fig-lightbox-title').textContent`);
      assert.match(w1LbTitle, /1ω R_AHE/);
      assert.match(w1LbTitle, /30deg/);
      assert.match(w1LbTitle, /137 Hz/);
      await run(`$('#ov-fig-lightbox .ov-fig-lb-close').click();`);

      // 4. Switch device back to 0deg (still 137 Hz) -> back to empty state
      await run(`
        const dsel = $('.ov-card[data-uid="smp_freq"] .ov-temp-device');
        dsel.value = '0deg';
        dsel.dispatchEvent(new Event('change', { bubbles: true }));
      `);
      await until(`$('.ov-card[data-uid="smp_freq"] [data-fig-id="temp-stack"] .ov-fig-empty')`, '0deg empty state again');
      await until(`$('.ov-card[data-uid="smp_freq"] [data-fig-id="temp-vt"] .ov-fig-empty')`, '0deg vt empty state again');

      // 5. Switch condition back to 13.7 Hz (g:g_0) on 0deg -> recovers 0deg 13.7 Hz data
      await run(`
        const sel = $('.ov-card[data-uid="smp_freq"] .ov-angle-block');
        sel.value = 'g:g_0';
        sel.dispatchEvent(new Event('change', { bubbles: true }));
      `);
      await until(`$('.ov-card[data-uid="smp_freq"] [data-fig-id="temp-stack"] path[data-id*="g_0_0"]')`, '0deg 13.7 Hz temp-stack recovered');
      await until(`$('.ov-card[data-uid="smp_freq"] [data-fig-id="temp-vt"] svg')?.textContent.includes('1ω R_AHE')`, '0deg 13.7 Hz temp-vt recovered');
      await run(`$('.ov-card[data-uid="smp_freq"] .ov-toggle').click();`);
    });
  }
  assert.deepEqual(pageErrors, [], `unexpected page errors: ${pageErrors.join('; ')}`);
} finally {
  ws?.close();
  chrome.kill();
  server.close();
}
