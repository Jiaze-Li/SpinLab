// #666 part G: the research topic pages of the end-to-end acceptance, in real headless Chrome at phone (390x844) and
// computer (1440x900) size, opened from the links the commands returned.
//   node scripts/research_e2e_pages.mjs <page-input.json> <captures dir>
// <page-input.json> is written by scripts/research_e2e.py (the local site's address and the ids it was given). Nothing
// leaves this machine; screenshots and timings go to <captures dir>.
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { loadavg, tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { startChrome } from './start_chrome.mjs';

const input = JSON.parse(readFileSync(resolve(process.argv[2] ?? ''), 'utf8'));
const captures = resolve(process.argv[3] ?? '');
mkdirSync(captures, { recursive: true });
const base = input.site;
const chromePath = process.env.SPINLAB_CHROME ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const SIZES = { phone: { width: 390, height: 844, mobile: true, scale: 2 }, desktop: { width: 1440, height: 900, mobile: false, scale: 1 } };
const T1 = input.topic1;
const prefix = (name) => name.split(' ')[0];
const week2Prefixes = input.names.slice(10, 20).map(prefix).sort();

const profile = mkdtempSync(join(tmpdir(), 'spinlab-e2e-chrome-'));
const { chrome, wsUrl } = await startChrome(chromePath, profile);
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
let ws;
const pending = new Map();
const requested = [];
const transferred = new Map();
let nextId = 1;
let chromeEnded = null;
chrome.on('exit', (code, signal) => {
  chromeEnded = `Chrome exited (code ${code}, signal ${signal})`;
  for (const command of pending.values()) command.fail(new Error(chromeEnded));
  pending.clear();
});
const send = (method, params = {}, sessionId) => new Promise((done, fail) => {
  if (chromeEnded) return fail(new Error(`${method}: ${chromeEnded}`));
  const id = nextId++;
  // A command that is never answered (the page or the browser is gone) fails with the reason, never hangs.
  const timer = setTimeout(() => { pending.delete(id); fail(new Error(`${method} was not answered in 60 s; ${chromeEnded ?? 'Chrome is still running'}; load average ${loadavg().map((x) => x.toFixed(1)).join('/')}`)); }, 60000);
  pending.set(id, { done: (v) => { clearTimeout(timer); done(v); }, fail: (e) => { clearTimeout(timer); fail(e); } });
  ws.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
});
const isTransientNavigationError = (error) =>
  /Inspected target navigated or closed|Execution context was destroyed/i.test(String(error?.message ?? error));
async function until(fn, what, ms = 30000) {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    try {
      const value = await fn();
      if (value) return value;
    } catch (error) {
      if (!chromeEnded && isTransientNavigationError(error)) {
        await sleep(80);
        continue;
      }
      throw error;
    }
    await sleep(80);
  }
  throw new Error(`timed out waiting for ${what}`);
}

const report = { sizes: {} };
try {
  ws = new WebSocket(wsUrl);
  await new Promise((done, fail) => { ws.onopen = done; ws.onerror = fail; });
  ws.onmessage = ({ data }) => {
    const msg = JSON.parse(data);
    if (msg.method === 'Network.requestWillBeSent') requested.push(msg.params.request.url);
    if (msg.method === 'Network.loadingFinished') transferred.set(msg.params.requestId, msg.params.encodedDataLength);
    const waiting = msg.id && pending.get(msg.id);
    if (!waiting) return;
    pending.delete(msg.id);
    if (msg.error) waiting.fail(new Error(msg.error.message)); else waiting.done(msg.result);
  };

  for (const [sizeName, size] of Object.entries(SIZES)) {
    const { targetId } = await send('Target.createTarget', { url: 'about:blank' });
    const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true });
    await send('Network.enable', {}, sessionId);
    await send('Network.setBypassServiceWorker', { bypass: true }, sessionId);
    await send('Network.setCacheDisabled', { cacheDisabled: true }, sessionId);
    await send('Emulation.setDeviceMetricsOverride', { width: size.width, height: size.height, deviceScaleFactor: size.scale, mobile: size.mobile }, sessionId);
    const run = async (expression) => {
      for (let attempt = 0; ; attempt++) {
        try {
          const out = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }, sessionId);
          if (out.exceptionDetails) throw new Error(JSON.stringify(out.exceptionDetails));
          return out.result.value;
        } catch (error) {
          if (!chromeEnded && attempt < 3 && isTransientNavigationError(error)) {
            await sleep(100);
            continue;
          }
          throw error;
        }
      }
    };
    const shot = async (label) => {
      const image = await send('Page.captureScreenshot', { format: 'png' }, sessionId);
      writeFileSync(join(captures, `${sizeName}-${label}.png`), Buffer.from(image.data, 'base64'));
    };
    const text = (selector) => run(`document.querySelector(${JSON.stringify(selector)})?.innerText ?? ''`);
    const timings = {};
    const open = async (query, label) => {
      const mark = requested.length;
      const started = Date.now();
      const ready = () => until(async () => { const s = await run(`document.getElementById('topics-root')?.dataset.state`); return s && s !== 'loading'; }, `page ${query}`, 20000);
      await send('Page.navigate', { url: `${base}/topics.html${query}` }, sessionId);
      try {
        await ready();
      } catch (error) {
        // Say where it stuck, so a timeout is a diagnosis and not just a number: whether the page script ran, whether the
        // browser's IndexedDB (which the page opens first) answers, and the machine's load. One reload is allowed and is
        // recorded in the report as a stall, never hidden; a second stall fails.
        const where = await run(`(async () => ({ readyState: document.readyState, state: document.getElementById('topics-root')?.dataset.state ?? null,
          indexedDB: await new Promise((r) => { const q = indexedDB.open('spinlab-mobile-v1'); q.onsuccess = () => r('opened'); q.onerror = () => r('error'); q.onblocked = () => r('blocked'); setTimeout(() => r('no answer in 5 s'), 5000); }) }))()`).catch((e) => String(e));
        const stall = { page: query, where, lastRequests: requested.slice(-3), loadAverage: loadavg().map((x) => Number(x.toFixed(1))) };
        (report.stalls ??= []).push(stall);
        console.log(`STALL ${JSON.stringify(stall)}`);
        if (report.stalls.length > 1) throw new Error(`${error.message}; ${JSON.stringify(stall)}`);
        await send('Page.navigate', { url: `${base}/topics.html${query}` }, sessionId);
        await ready();
      }
      await sleep(300);
      timings[label] = { ms: Date.now() - started, imagesRequested: requested.slice(mark).filter((u) => /\.png(\?|$)/.test(u)).length, requests: requested.length - mark };
    };
    const quality = async (label) => {
      const q = await run(`(() => {
        const small = [];
        for (const el of document.querySelectorAll('#topics-root *')) {
          const own = [...el.childNodes].some((n) => n.nodeType === 3 && n.textContent.trim());
          if (!own || !el.getClientRects().length) continue;
          const px = parseFloat(getComputedStyle(el).fontSize);
          if (px < 12) small.push(el.tagName + ':' + el.textContent.trim().slice(0, 30) + ':' + px);
        }
        return { overflow: document.documentElement.scrollWidth - window.innerWidth, small, errors: document.querySelectorAll('.rs-error').length };
      })()`);
      assert.ok(q.overflow <= 0, `${sizeName} ${label}: page is ${q.overflow}px wider than the screen`);
      assert.deepEqual(q.small, [], `${sizeName} ${label}: text under 12px`);
      return q;
    };
    const choose = (dim, value) => run(`(() => { const s = document.querySelector('[data-dim="${dim}"]'); s.value = ${JSON.stringify(value)}; s.dispatchEvent(new Event('change', { bubbles: true })); })()`);

    // The coverage table is folded away, on a harmonic batch report inside the standard plots as well.
    const openCoverage = () => run(`(() => {
      for (let d = document.querySelector('#rs-coverage').closest('details'); d; d = d.parentElement.closest('details')) d.open = true;
    })()`);

    if (input.harmonic) {
      await harmonicReport({ open, run, text, quality, shot });
      report.sizes[sizeName] = timings;
      results_ok(sizeName);
      await send('Target.closeTarget', { targetId });
      continue;
    }

    // 1. recent updates: the newest first, across both topics
    await open('', 'recent');
    assert.equal(await run(`document.getElementById('topics-root').dataset.state`), 'ready');
    const recent = await run(`[...document.querySelectorAll('.rs-news-list')[0].querySelectorAll('h3')].map((h) => h.innerText)`);
    assert.equal(recent.length, 4, `four updates across two topics: ${recent}`);
    assert.match(recent[0], /Judgement: Sample 9/, 'the newest update first');
    await quality('recent');
    await shot('01-recent');

    // 2. the topic home: 3-tab minimalist layout (Summary default, Analyses, Figures on demand)
    await open(`?topic=${T1}`, 'topic-home');
    const home = await run(`({ tabs: [...document.querySelectorAll('.rs-topic-tab')].map((b) => b.innerText), badge: document.querySelector('.rs-draftline')?.innerText ?? '',
      judgement: document.querySelector('[data-section="judgement"]')?.innerText ?? '',
      synth: document.querySelector('[data-panel="summary"]')?.innerText ?? '' })`);
    assert.deepEqual(home.tabs, ['Summary', 'Analyses', 'Figures']);
    assert.match(home.badge, /AI draft · not adopted/);
    assert.match(home.synth, /Sample 15 disagrees with the rest/, 'the counterexample is in the answer');
    assert.match(home.synth, /Samples 18–20 cannot be compared/, 'the condition mismatch is reported, not compared');
    assert.match(home.synth, /Sample 15 is the exception/, 'the known claim carries its limit');
    assert.doesNotMatch(home.judgement, /device is positive at 30 K and 2 mA\.\s*$/m, 'an unqualified revised claim does not stand as known');
    await quality('topic home');
    await shot('02-topic-home-answer');
    // The claim of week 1 that week 2 revised is marked on its own page and links to the revising claim.
    await open(`?topic=${T1}&update=${input.week1}`, 'week1-revised-mark');
    const mark = await run(`({ text: document.querySelector('#claim-c1 .rs-revised')?.innerText ?? '', href: document.querySelector('#claim-c1 .rs-revised a')?.getAttribute('href') ?? '' })`);
    assert.match(mark.text, /Revised later/);
    assert.match(mark.href, new RegExp(`update=${input.week2}#claim-c1`));
    await shot('02b-week1-revised-mark');
    await open(`?topic=${T1}&tab=figures`, 'topic-home-figures');

    // 3. coverage of Samples 1-20
    const union = await run(`(() => {
      const rows = [...document.querySelectorAll('#rs-coverage tbody tr')];
      const cell = (r, l) => r.querySelector('td[data-label="' + l + '"]');
      const names = [...new Set(rows.map((r) => cell(r, 'Sample').innerText.split(' ')[0]))].sort();
      return { rows: rows.length, names, options: document.querySelectorAll('#rs-cov-sample option').length,
        states: [...new Set(rows.map((r) => (cell(r, 'State') ?? cell(r, 'Status'))?.innerText ?? ''))] };
    })()`);
    assert.deepEqual(union.names, input.names.map(prefix).sort(), 'the topic home lists Samples 1–20');
    assert.ok(union.rows >= 60 + 60, `coverage lists every combination of both weeks (${union.rows})`);
    await run(`document.querySelector('#rs-coverage').scrollIntoView()`);
    await shot('03-coverage');
    report.coverageRows = union.rows;
    await quality('coverage');

    // 4. what is missing and why: one device only at 70 K (Sample 9); a 60° device that recorded 3ω only (Sample 5)
    await open(`?topic=${T1}&update=${input.week1}&k=loopOverlay&s=${input.sampleIDs[8]}&t=70&h=3&d=30deg&v=processed#figures`, 'missing-reference');
    assert.match(await text('#rs-viewer'), /only one device[\s\S]*nothing to compare/i, 'the reason is on the page');
    assert.equal(await run(`document.querySelectorAll('#rs-viewer img').length`), 0, 'no figure is invented');
    await shot('04-missing-reference');
    await open(`?topic=${T1}&update=${input.week1}&k=loopOverlay&s=${input.sampleIDs[4]}&t=30&h=1&d=${encodeURIComponent('0deg + 30deg + 60deg')}&v=processed#figures`, 'missing-harmonic');
    await openCoverage();
    // The 60° device is drawn in the 3ω figure only; the 1ω figure of the other two says which device has no 1ω.
    assert.match(await text('#rs-coverage'), /no 1ω/i);
    await quality('missing');

    // 5. finding -> figure -> Dataset (week 1)
    await open(`?topic=${T1}&update=${input.week1}`, 'update-week1');
    assert.match(await text('.rs-summary'), /ten Samples|positive/i);
    await run(`document.querySelectorAll('.rs-claim details').forEach((d) => { d.open = true; })`);
    const found = await run(`(() => {
      const claim = document.querySelector('#claim-c1');
      const evidence = claim.querySelector('.rs-evidence');
      const link = evidence.querySelector('a[href*="k="]');
      return { claim: claim.innerText.slice(0, 160), dataset: evidence.querySelector('.rs-dataset')?.innerText ?? '', figureHref: link?.getAttribute('href') ?? '',
        sampleHref: evidence.querySelector('a[href^="./index.html?sample="]')?.getAttribute('href') ?? '', revised: document.querySelectorAll('.rs-dataset-revised').length };
    })()`);
    assert.match(found.claim, /positive/i, 'the finding is readable');
    assert.match(found.dataset, /dst_[0-9a-f]+ r\d/, 'the Dataset and its revision are named');
    assert.ok(found.figureHref, 'the evidence links its figure');
    assert.match(found.sampleHref, /^\.\/index\.html\?sample=smp_/, 'the Sample links to the Library');
    assert.ok(found.revised >= 1, 'the Dataset revised since is marked on the old update');
    await run(`document.querySelector('#claim-c1').scrollIntoView()`);
    await shot('05-finding-evidence');
    await run(`document.querySelector('#claim-c1 .rs-evidence a[href*="k="]').click()`);
    await until(async () => await run(`document.querySelector('#rs-viewer img')?.complete && document.querySelector('#rs-viewer img').naturalWidth > 0`), 'the figure image to load');
    const figure = await run(`({ src: document.querySelector('#rs-viewer img').getAttribute('src'), w: document.querySelector('#rs-viewer img').naturalWidth, url: location.search })`);
    assert.match(figure.src, new RegExp(input.week1), 'week 1 shows its own figure');
    assert.ok(figure.w >= 400, `the figure is drawn at a readable size (${figure.w}px)`);
    await run(`document.querySelector('#rs-viewer').scrollIntoView()`);
    await shot('06-figure');
    await quality('week 1');

    // 6. week 2 alone: Samples 11-20 only, the counterexample and the mismatch
    await open(`?topic=${T1}&update=${input.week2}`, 'update-week2');
    await openCoverage();
    const names2 = await run(`[...new Set([...document.querySelectorAll('#rs-coverage tbody td[data-label="Sample"]')].map((c) => c.innerText.split(' ')[0]))].sort()`);
    assert.deepEqual(names2, week2Prefixes, 'the week 2 page lists Samples 11–20 only');
    await run(`document.querySelectorAll('.rs-claim details').forEach((d) => { d.open = true; })`);
    const week2 = await run(`({ against: [...document.querySelectorAll('.rs-against')].map((x) => x.innerText), c3: document.querySelector('#claim-c3')?.innerText ?? '',
      own: [...document.querySelectorAll('#rs-figures [data-fig]')].length, ownIds: document.querySelector('#rs-figures')?.innerHTML.includes(${JSON.stringify(input.week1)}) })`);
    assert.ok(week2.against.some((a) => /Revises/.test(a)), 'the claim that revises week 1 is linked to it');
    assert.match(week2.c3, /5 mA rms/, 'the 5 mA condition is visible, not compared');
    assert.ok(!week2.ownIds, 'week 2 names no figure of week 1');
    await run(`document.querySelector('#claim-c2').scrollIntoView()`);
    await shot('07-week2-counterexample');
    await quality('week 2');

    // 7. two temperatures side by side on a computer, stacked on a phone
    await open(`?topic=${T1}&update=${input.week1}&k=loopOverlay&s=${input.sampleIDs[0]}&t=30&h=3&d=${encodeURIComponent('0deg + 30deg')}&v=processed&cmp=temperature&cv=70`, 'compare');
    const cmp = await run(`(() => { const p = [...document.querySelectorAll('.rs-compare .rs-panel')].map((x) => x.getBoundingClientRect());
      return { n: p.length, sameRow: Math.abs(p[0].top - p[1].top) < 4, leftA: p[0].left, leftB: p[1].left, imgs: document.querySelectorAll('.rs-compare img').length }; })()`);
    assert.equal(cmp.n, 2);
    assert.equal(cmp.imgs, 2, 'both figures are shown');
    if (sizeName === 'desktop') assert.ok(cmp.sameRow && cmp.leftB > cmp.leftA + 300, 'side by side on a computer');
    else assert.ok(!cmp.sameRow && Math.abs(cmp.leftA - cmp.leftB) < 4, 'one column on a phone');
    await run(`document.querySelector('#rs-viewer').scrollIntoView()`);
    await shot('08-compare');
    await quality('compare');
    // the same selection after a reload (the address holds it)
    await send('Page.navigate', { url: `${base}/topics.html${await run('location.search')}` }, sessionId);
    await until(async () => (await run(`document.querySelectorAll('.rs-compare .rs-panel').length`)) === 2, 'compare restored from the address');

    // 8. the second topic shares Sample 1; the Sample page lists both; the Sample opens in the Library and back
    await open(`?sample=${input.sample1}`, 'sample-research');
    assert.equal(await run(`document.querySelectorAll('.rs-cards')[0].querySelectorAll('.rs-card').length`), 2, 'Sample 1 is in both topics');
    assert.match(await text('#topics-root'), /Sign of the 3ω R_AHE/);
    assert.match(await text('#topics-root'), /Temperature dependence/);
    await shot('09-sample-in-two-topics');
    const libraryURL = await run(`document.querySelector('#topics-root a[href^="./index.html?sample="]')?.href`);
    assert.equal(libraryURL, `${base}/index.html?sample=${encodeURIComponent(input.sample1)}`, 'the link targets Sample 1');
    await send('Page.navigate', { url: libraryURL }, sessionId);
    await until(() => run(`!!document.querySelector('.ov-card[data-open]')`), 'the Library opens the linked Sample');
    const links = await until(() => run(`(() => {
      const section = document.querySelector('#metadata-body [data-research-for]');
      if (!section?.querySelector('[data-research-topics]')) return null;
      return { sample: section.dataset.researchFor,
        topics: [...section.querySelectorAll('[data-research-topics] a')].map(a => a.href),
        updates: [...section.querySelectorAll('[data-research-updates] a')].map(a => a.href) };
    })()`), 'the Library shows research for the selected Sample');
    assert.equal(links.sample, input.sample1, 'the research page opens the right Sample');
    assert.ok(await run(`!!document.querySelector('a[href="./news.html"]')`), 'the Library links to News');
    const topicURL = `${base}/topics.html?topic=${T1}`;
    assert.deepEqual(links.topics.sort(), [topicURL, `${base}/topics.html?topic=${input.topic2}`].sort());
    assert.ok(links.updates.includes(`${topicURL}&update=${input.week1}`), 'the original update is linked');
    assert.ok((await run(`document.querySelectorAll('.ov-card').length`)) >= 20, 'the Library lists the Samples');
    await shot('10-library-sample');
    await send('Page.navigate', { url: links.topics.find(url => url === topicURL) }, sessionId);
    await until(() => run(`document.getElementById('topics-root')?.dataset.state === 'ready' && !!document.querySelector('#now-h')`), 'back to the topic from the Library');
    assert.match(await text('#topics-root'), /Sample 15 disagrees with the rest/);
    await shot('10b-back-to-topic');
    // 9. a judgement-only update reads well
    await open(`?topic=${T1}&update=${input.week4}`, 'update-judgement-only');
    assert.match(await text('#topics-root'), /no figures/i);
    assert.match(await text('.rs-summary'), /nothing new was measured/);
    await quality('no figures');
    await shot('11-judgement-only');

    // 10. the second topic's link opens its own update; week 1's link still opens week 1
    await open(`?topic=${input.topic2}&update=${input.week3}`, 'topic2-update');
    assert.match(await text('.rs-summary'), /about 80%/);
    await open(`?topic=${T1}&update=${input.week1}`, 'week1-again');
    assert.match(await text('#topics-root'), /Week 1: Samples 1–10/);
    report.sizes[sizeName] = timings;
    results_ok(sizeName);
    await send('Target.closeTarget', { targetId });
  }
  const outside = requested.filter((url) => !url.startsWith(base) && !/^(data|about|blob):/.test(url));
  assert.deepEqual(outside, [], 'no request left this machine');
  report.totalBytesTransferred = [...transferred.values()].reduce((a, b) => a + b, 0);
  writeFileSync(join(captures, 'pages-timings.json'), JSON.stringify(report, null, 2));
  console.log(`RESEARCH_E2E_PAGES_PASS captures=${captures}`);
} finally {
  ws?.close();
  chrome.kill('SIGKILL');
  await sleep(300);
  rmSync(profile, { recursive: true, force: true });
}

// The harmonic batch report, read from the files Workbench wrote for a Sample with 0°, 30° and 60° devices.
async function harmonicReport({ open, run, text, quality, shot }) {
  await open('', 'harmonic-news');
  assert.equal(await run(`document.querySelectorAll('.rs-news-list > li').length`), 5, 'one more News entry');
  await open(`?topic=${T1}&update=${input.harmonic}`, 'harmonic-report');
  const rows = await run(`(() => {
    const out = {};
    let head;
    for (const el of document.querySelector('.hr-selected').children) {
      if (el.matches('.hr-temp')) head = el;
      if (el.matches('.hr-plots')) out[head.querySelector('strong').innerText] = { notes: head.querySelector('small').innerText,
        figures: [...el.querySelectorAll('figure')].map((f) => [f.querySelector('figcaption').innerText,
          [...f.querySelectorAll('path[data-device]')].map((line) => line.dataset.device + ' ' + line.getAttribute('stroke'))]) };
    }
    return out;
  })()`);
  assert.deepEqual(Object.keys(rows), ['90 K', '80 K', '70 K', '30 K'], 'one row per temperature, measured temperatures within the tolerance together');
  for (const row of Object.values(rows)) assert.deepEqual(row.figures.map(([title]) => title.replace(/\s.V$/, '').trim()), ['1ω X', '2ω Y', '3ω X']);
  const angles = (row) => row.figures.map(([, lines]) => lines.map((line) => line.split(' ')[0]));
  const all = ['0deg', '30deg', '60deg'];
  assert.deepEqual(angles(rows['30 K']), [all, all, all], 'three angles in one plot');
  assert.deepEqual(angles(rows['70 K']), [all, all, all]);
  assert.deepEqual(angles(rows['80 K']), Array(3).fill(['0deg', '0deg', '60deg']), 'both sweeps of a repeated device are drawn');
  assert.deepEqual(angles(rows['90 K']), Array(3).fill(['30deg', '60deg']), 'the other angles are shown without 0°');
  assert.match(rows['30 K'].notes, /1ω mismatch vs 0° at 60° \(r = [\d.]+, difference [\d.]+%\), not ranked/);
  assert.equal(rows['70 K'].notes, '');
  assert.match(rows['80 K'].notes, /0° has 2 sweeps, all shown, not ranked/);
  assert.match(rows['90 K'].notes, /No 0° reference, not ranked/);
  assert.match(await run(`document.querySelector('.hr-report details').textContent`), /r ≥ 0\.99 and offset-corrected RMS mismatch ≤ 5%/, "the limits Workbench recorded");
  // One colour per angle and one shade per repeat, the same in the legend, the plots, the enlarged plot and Details.
  const colours = (selector) => run(`[...new Set([...document.querySelectorAll('${selector} path[data-device]')].map((l) => l.dataset.device + (l.dataset.repeat > 0 ? ' #' + l.dataset.repeat : '') + ' ' + l.getAttribute('stroke')))].sort()`);
  const legend = (selector) => run(`[...document.querySelectorAll('${selector} .hr-legend span')].map((s) => s.innerText.replace('°', 'deg') + ' ' + s.style.getPropertyValue('--trace')).sort()`);
  const main = await colours('.hr-selected');
  assert.deepEqual(main.map((c) => c.replace(/ (#[0-9a-fA-F]{6}|color-mix.*)$/, '')).sort(), ['0deg', '0deg #1', '0deg #2', '30deg', '60deg'], 'the two sweeps of 0° at 80 K are numbered');
  const drawn = await run(`['1', '2'].map((n) => getComputedStyle(document.querySelector('.hr-selected path[data-device="0deg"][data-repeat="' + n + '"]')).stroke)`);
  assert.ok(drawn.every((c) => c && c !== 'none') && drawn[0] !== drawn[1], 'a repeat is drawn in another shade: ' + drawn);
  assert.deepEqual(await legend('.hr-selected'), main);
  const cells = () => run(`Object.fromEntries([...document.querySelectorAll('.hr-table [data-sample]')].map((r) => [r.querySelector('strong').innerText.match(/\\d+°/)[0], [...r.children].slice(1).map((c) => c.innerText.trim())]))`);
  const third = await cells();
  assert.deepEqual(Object.keys(third).sort(), ['30°', '60°'], 'each other angle is one entry against 0°');
  assert.deepEqual([third['60°'][0], third['60°'][1], third['60°'][3]], ['N/A', 'N/A', '—'], 'no 0°, a repeated 0° and a failed check are not ranked');
  assert.match(third['60°'][2], /^-\d/, '60° minus 0° is negative');
  await run(`document.querySelector('[data-metric="2"]').click()`);
  assert.equal((await cells())['60°'][2], '-1.000', 'the opposite 2ω Y loops, not X');
  await quality('harmonic report');
  await shot('12-harmonic-report');
  await run(`document.querySelector('.hr-selected [data-channel="2"]').click()`);
  assert.match(await text('dialog[open]'), /2ω Y/);
  assert.ok((await colours('dialog[open]')).every((c) => main.includes(c)), 'the enlarged plot keeps the colours');
  await shot('13-harmonic-zoom');
  await run(`document.querySelector('dialog[open]').close(); document.querySelector('.hr-si > summary').click()`);
  await until(() => run(`document.querySelectorAll('.hr-si[open] figure').length === 12`), 'every plot in Details after one click');
  assert.deepEqual(await colours('.hr-si'), main);
  assert.deepEqual(await legend('.hr-si'), main);
  assert.match(await text('.hr-si'), /At 70 K the 3ω X loop at 60° is smaller than at 0°/, 'the analysis of the Sample is with its plots');
  assert.ok(await run(`!!document.querySelector('.hr-si a[href="#claim-c1"]') && !!document.querySelector('#claim-c1')`), 'and leads to its evidence');
  await quality('harmonic details');
  // An update without the supplement keeps its viewer.
  await open(`?topic=${T1}&update=${input.week4}`, 'harmonic-other-update');
  assert.equal(await run(`document.querySelectorAll('.hr-report').length`), 0);
}

function results_ok(name) { console.log(`${name}: ok`); }
