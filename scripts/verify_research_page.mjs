#!/usr/bin/env node
// Online readability check for a published SpinLab research topic and update (#711).
// Usage: node scripts/verify_research_page.mjs <spec.json>
// Opens the update link and the topic link in headless Chrome via CDP and checks:
//   - HTTP 401/403 or login redirect -> status: "notVerified" (never bypass access control)
//   - missing/blank page, stuck loading, error state, or failed JS/CSS -> status: "notReadable"
//   - update title/summary rendered in DOM
//   - when expectFigures is true: every rendered <img> loads (complete && naturalWidth > 0) and no key figure fails
//   - zero-figure updates are judged by rendered text
// Prints one JSON object to stdout. Exit code 0 always (caller reads status).
import { get } from 'node:https';
import { spawn } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const specPath = process.argv[2];
if (!specPath || !existsSync(specPath)) {
  console.log(JSON.stringify({ status: 'notVerified', reason: 'Missing verification spec file.', checks: {} }));
  process.exit(0);
}
const spec = JSON.parse(readFileSync(specPath, 'utf8'));
const site = String(spec.site || '').replace(/\/+$/, '');
const siteOrigin = new URL(site).origin;
const topicID = String(spec.topicID || '');
const updateID = String(spec.updateID || '');
const title = String(spec.title || '').trim();
const summary = String(spec.summary || '').trim();
const expectFigures = Boolean(spec.expectFigures);
const keyFigurePaths = Array.isArray(spec.keyFigurePaths) ? spec.keyFigurePaths : [];
const timeoutMs = Math.max(3000, Number(spec.timeoutMs || 25000));

// Keep the token out of Chrome (including redirects, service workers and profile files).
// Only the verifier's own direct TLS GET sees it. Never forward browser headers, cookies
// or redirect destinations, and never proxy a request to another origin.
const access = process.argv[3] === '--access-stdin' ? JSON.parse(readFileSync(0, 'utf8')) : null;
let accessDenied = false;
async function fulfillPrivate({ requestId, request }, sessionId) {
  const fail = () => send('Fetch.failRequest', { requestId, errorReason: 'BlockedByClient' }, sessionId);
  const url = new URL(request.url);
  if (accessDenied || request.method !== 'GET' || url.protocol !== 'https:' ||
      url.origin !== access.site || siteOrigin !== access.site || url.username || url.password ||
      url.pathname.startsWith('/api/')) return fail();
  const response = await new Promise((resolve, reject) => {
    const req = get(url, {
      agent: false,
      rejectUnauthorized: true,
      headers: {
        'CF-Access-Client-Id': access.id,
        'CF-Access-Client-Secret': access.secret,
        'Accept-Encoding': 'identity',
        'Cache-Control': 'no-cache',
      },
    }, resolve);
    req.on('error', reject);
    req.setTimeout(10000, () => req.destroy(new Error('request timed out')));
  });
  const code = response.statusCode;
  // Preserve the canonical Pages URL so relative paths are resolved by Chrome.
  if (code >= 300 && code < 400 && url.pathname === '/topics.html' && response.headers.location) {
    const destination = new URL(response.headers.location, url);
    if (destination.href === siteOrigin + '/topics' + url.search) {
      response.destroy();
      return send('Fetch.fulfillRequest', {
        requestId, responseCode: code, responseHeaders: [{ name: 'Location', value: destination.href }],
      }, sessionId);
    }
  }
  if ((code >= 300 && code < 400) || code === 401 || code === 403) {
    accessDenied = true;
    response.destroy();
    return fail();
  }
  const chunks = [];
  let size = 0;
  for await (const chunk of response) {
    size += chunk.length;
    if (size > 64 * 1024 * 1024) return fail();
    chunks.push(chunk);
  }
  const bytes = Buffer.concat(chunks);
  const responseHeaders = [{ name: 'Cache-Control', value: 'no-store' }];
  for (const name of ['content-type', 'content-security-policy', 'x-content-type-options', 'content-encoding']) {
    const value = response.headers[name];
    if (value) responseHeaders.push({ name, value });
  }
  if ([access.id, access.secret].some(key => bytes.includes(key) || responseHeaders.some(h => h.value.includes(key)))) {
    accessDenied = true;
    return fail();
  }
  return send('Fetch.fulfillRequest', {
    requestId, responseCode: code, responseHeaders, body: bytes.toString('base64'),
  }, sessionId);
}

function findChrome() {
  const candidates = [
    process.env.SPINLAB_CHROME,
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    '/Applications/Chromium.app/Contents/MacOS/Chromium',
  ].filter(Boolean);
  for (const c of candidates) {
    if (existsSync(c)) return c;
  }
  return null;
}

const chromePath = findChrome();
if (!chromePath) {
  console.log(JSON.stringify({ status: 'notVerified', reason: 'No headless Chrome browser found on this machine.', checks: {} }));
  process.exit(0);
}

const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
const profile = mkdtempSync(join(tmpdir(), 'spinlab-verify-page-'));
const chrome = spawn(
  chromePath,
  [
    '--headless=new',
    '--disable-gpu',
    '--no-first-run',
    '--no-default-browser-check',
    '--disable-background-networking',
    '--remote-debugging-port=0',
    `--user-data-dir=${profile}`,
    'about:blank',
  ],
  { stdio: 'ignore' },
);
// On every way out, also process.exit(): Chrome writes its profile until it is gone, so retry.
process.on('exit', () => {
  try { chrome.kill('SIGKILL'); } catch {}
  try { rmSync(profile, { recursive: true, force: true, maxRetries: 20, retryDelay: 100 }); } catch {}
});

let ws;
const pending = new Map();
let nextId = 1;
const send = (method, params = {}, sessionId) =>
  new Promise((done, fail) => {
    const id = nextId++;
    const timer = setTimeout(() => {
      pending.delete(id);
      fail(new Error(`${method} timed out`));
    }, timeoutMs);
    pending.set(id, {
      done: (v) => { clearTimeout(timer); done(v); },
      fail: (e) => { clearTimeout(timer); fail(e); },
    });
    ws.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
  });

async function checkOnePage(sessionId, url, { expectText = false, checkImages = false, probeFigures = [] }) {
  const docResponses = [];
  const failedAssets = [];
  const failedFigures = [];
  const reqUrls = new Map();
  let mainDocStatus = null;
  let mainDocUrl = url;

  const onMessage = (msg) => {
    if (msg.sessionId !== sessionId) return;
    if (msg.method === 'Network.requestWillBeSent') {
      reqUrls.set(msg.params.requestId, msg.params.request.url);
    } else if (msg.method === 'Network.responseReceived') {
      const { requestId, response, type } = msg.params;
      if (type === 'Document') {
        docResponses.push({ url: response.url, status: response.status });
        mainDocStatus = response.status;
        mainDocUrl = response.url;
      } else if (response.status >= 400 && response.url.startsWith(siteOrigin)) {
        if (type === 'Script' || type === 'Stylesheet') {
          failedAssets.push({ url: response.url, type, status: response.status });
        } else if (type === 'Image') {
          failedFigures.push({ url: response.url, status: response.status });
        }
      }
    } else if (msg.method === 'Network.loadingFailed') {
      const failedUrl = reqUrls.get(msg.params.requestId) || '';
      if (failedUrl.startsWith(siteOrigin)) {
        if (msg.params.type === 'Script' || msg.params.type === 'Stylesheet') {
          failedAssets.push({ url: failedUrl, type: msg.params.type, error: msg.params.errorText || 'failed' });
        } else if (msg.params.type === 'Image') {
          failedFigures.push({ url: failedUrl, error: msg.params.errorText || 'failed' });
        }
      }
    }
  };

  listeners.add(onMessage);
  try {
    const evalJs = async (expression) => {
      const out = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }, sessionId);
      if (out.exceptionDetails) return { __error: out.exceptionDetails.text || 'JS error' };
      return out.result?.value;
    };

    await send('Page.navigate', { url }, sessionId);
    const deadline = Date.now() + timeoutMs;
    let info = null;
    while (Date.now() < deadline) {
      await sleep(120);
      if (accessDenied) return { status: "notVerified" };
      if (mainDocStatus === 401 || mainDocStatus === 403) {
        return { status: 'notVerified', reason: `access control (HTTP ${mainDocStatus})`, failedAssets, failedFigures };
      }
      if (mainDocUrl && !mainDocUrl.startsWith(siteOrigin)) {
        return { status: 'notVerified', reason: 'redirected to a sign-in or external page', failedAssets, failedFigures };
      }
      try {
        info = await evalJs(`(() => {
          const root = document.getElementById('topics-root');
          const pw = !!document.querySelector('input[type="password"]');
          const text = root ? root.innerText || '' : (document.body ? document.body.innerText || '' : '');
          const imgs = [...document.querySelectorAll('#topics-root img')].map((img) => {
            // A lazy image inside a closed section would wait for a reader to open it (#789).
            img.loading = 'eager';
            const raw = img.getAttribute('src') || '';
            let resolvedPath = '';
            try { resolvedPath = new URL(raw, location.href).pathname; } catch { resolvedPath = raw; }
            return {
              src: raw,
              pathname: resolvedPath,
              complete: img.complete,
              naturalWidth: img.naturalWidth,
            };
          });
          return {
            readyState: document.readyState,
            hasRoot: !!root,
            state: root ? (root.dataset.state || '') : '',
            hasPassword: pw,
            title: document.title || '',
            text: text.slice(0, 8000),
            imgs,
          };
        })()`);
      } catch {
        continue;
      }
      if (!info || info.__error) continue;
      if (!info.hasRoot && info.readyState === 'complete') break;
      if (failedAssets.length > 0 && info.readyState === 'complete') break;
      if (info.hasRoot && info.state && info.state !== 'loading') {
        if (!checkImages || info.imgs.every((img) => img.complete)) break;
      }
    }

    if (mainDocStatus === 401 || mainDocStatus === 403) {
      return { status: 'notVerified', reason: `access control (HTTP ${mainDocStatus})`, failedAssets, failedFigures };
    }
    if (mainDocUrl && !mainDocUrl.startsWith(siteOrigin)) {
      return { status: 'notVerified', reason: 'redirected to a sign-in or external page', failedAssets, failedFigures };
    }
    if (mainDocStatus !== null && mainDocStatus >= 400) {
      return { status: 'notReadable', reason: `page returned HTTP ${mainDocStatus}`, failedAssets, failedFigures };
    }
    if (!info || info.__error) {
      return { status: 'notReadable', reason: 'page did not finish rendering in time', failedAssets, failedFigures };
    }
    if (!info.hasRoot) {
      if (info.hasPassword || /sign[\s-]?in|log[\s-]?in|cloudflare access/i.test(`${info.title} ${info.text}`)) {
        return { status: 'notVerified', reason: 'the site answered with a sign-in page', failedAssets, failedFigures };
      }
      return { status: 'notReadable', reason: 'topics.html is missing #topics-root (blank or wrong page)', failedAssets, failedFigures };
    }
    if (failedAssets.length > 0) {
      return {
        status: 'notReadable',
        reason: `missing script or stylesheet: ${failedAssets.map((a) => `${a.url} (${a.status || a.error})`).join(', ')}`,
        failedAssets,
        failedFigures,
      };
    }
    if (info.state !== 'ready') {
      return {
        status: 'notReadable',
        reason: `topics page ended in state "${info.state || 'unknown'}"`,
        state: info.state,
        failedAssets,
        failedFigures,
      };
    }
    if (expectText) {
      const needleTitle = title.slice(0, 40);
      const needleSummary = summary.slice(0, 40);
      const textMatched = (needleTitle && info.text.includes(needleTitle)) || (needleSummary && info.text.includes(needleSummary));
      if ((needleTitle || needleSummary) && !textMatched) {
        return {
          status: 'notReadable',
          reason: 'rendered update page does not show the expected update text',
          state: info.state,
          textMatched: false,
          failedAssets,
          failedFigures,
        };
      }
    }
    if (checkImages) {
      if (info.imgs.length === 0) {
        return {
          status: 'notReadable',
          reason: 'expected key figure(s), but the rendered update page has no <img> elements',
          state: info.state,
          imagesLoaded: 0,
          imagesFailed: 0,
          failedAssets,
          failedFigures,
        };
      }
      const broken = info.imgs.filter((img) => !img.complete || img.naturalWidth === 0);
      if (broken.length > 0) {
        return {
          status: 'notReadable',
          reason: `key figure failed to load in browser: ${broken.map((b) => b.src).join(', ')}`,
          state: info.state,
          imagesLoaded: info.imgs.length - broken.length,
          imagesFailed: broken.length,
          failedAssets,
          failedFigures,
        };
      }
      if (failedFigures.length > 0) {
        return {
          status: 'notReadable',
          reason: `missing key figure: ${failedFigures.map((f) => f.url).join(', ')}`,
          state: info.state,
          failedAssets,
          failedFigures,
        };
      }
      if (probeFigures.length > 0) {
        const mountedPaths = info.imgs
          .filter((img) => img.complete && img.naturalWidth > 0)
          .map((img) => img.pathname);
        const mountedSet = new Set(mountedPaths);
        const unmounted = probeFigures
          .map((rel) => ({ rel, wantPath: '/' + rel.replace(/^\/+/, '') }))
          .filter((item) => !mountedSet.has(item.wantPath));
        const missingInDom = [];
        for (const item of unmounted) {
          const ok = await evalJs(`new Promise((resolve) => {
            const img = new Image();
            const t = setTimeout(() => resolve(false), ${Math.max(3000, Math.min(timeoutMs, 15000))});
            img.onload = () => { clearTimeout(t); resolve(img.naturalWidth > 0); };
            img.onerror = () => { clearTimeout(t); resolve(false); };
            img.src = ${JSON.stringify(item.wantPath)};
          })`);
          if (ok !== true) missingInDom.push(item.rel);
        }
        if (missingInDom.length > 0) {
          return {
            status: 'notReadable',
            reason: `expected key figure(s) failed to load in browser: ${missingInDom.join(', ')}`,
            state: info.state,
            imagesLoaded: info.imgs.length + (unmounted.length - missingInDom.length),
            imagesFailed: missingInDom.length,
            failedAssets,
            failedFigures: missingInDom,
          };
        }
      }
      return {
        status: 'readable',
        state: info.state,
        textMatched: true,
        imagesLoaded: info.imgs.length,
        imagesFailed: 0,
        failedAssets: [],
        failedFigures: [],
      };
    }
    return {
      status: 'readable',
      state: info.state,
      textPresent: info.text.trim().length > 0,
      failedAssets: [],
      failedFigures: [],
    };
  } finally {
    listeners.delete(onMessage);
  }
}

const listeners = new Set();
try {
  const portFile = join(profile, 'DevToolsActivePort');
  for (let i = 0; i < 100 && !existsSync(portFile); i += 1) await sleep(50);
  if (!existsSync(portFile)) {
    console.log(JSON.stringify({ status: 'notVerified', reason: 'Headless Chrome did not start in time.', checks: {} }));
    process.exit(0);
  }
  const port = readFileSync(portFile, 'utf8').split('\n')[0];
  const info = await (await fetch(`http://127.0.0.1:${port}/json/version`)).json();
  ws = new WebSocket(info.webSocketDebuggerUrl);
  await new Promise((done, fail) => { ws.onopen = done; ws.onerror = fail; });
  ws.onmessage = ({ data }) => {
    const msg = JSON.parse(data);
    for (const listener of listeners) listener(msg);
    const waiting = msg.id && pending.get(msg.id);
    if (!waiting) return;
    pending.delete(msg.id);
    if (msg.error) waiting.fail(new Error(msg.error.message));
    else waiting.done(msg.result);
  };

  const { targetId } = await send('Target.createTarget', { url: 'about:blank' });
  const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true });
  await send('Network.enable', {}, sessionId);
  await send('Network.setBypassServiceWorker', { bypass: true }, sessionId);
  if (access) {
    listeners.add(msg => {
      if (msg.sessionId !== sessionId || msg.method !== 'Fetch.requestPaused') return;
      fulfillPrivate(msg.params, sessionId).catch(() => {
        send('Fetch.failRequest', { requestId: msg.params.requestId, errorReason: 'Failed' }, sessionId).catch(() => {});
      });
    });
    await send('Network.setCacheDisabled', { cacheDisabled: true }, sessionId);
    await send('Fetch.enable', { patterns: [{ urlPattern: '*', requestStage: 'Request' }] }, sessionId);
  }
  await send('Emulation.setDeviceMetricsOverride', { width: 1440, height: 900, deviceScaleFactor: 1, mobile: false }, sessionId);

  const updateUrl = `${site}/topics.html?topic=${encodeURIComponent(topicID)}&update=${encodeURIComponent(updateID)}`;
  const topicUrl = `${site}/topics.html?topic=${encodeURIComponent(topicID)}`;
  const updateCheck = await checkOnePage(sessionId, updateUrl, {
    expectText: true,
    checkImages: expectFigures,
    probeFigures: expectFigures ? keyFigurePaths : [],
  });
  let topicCheck = null;
  if (updateCheck.status === 'readable') {
    topicCheck = await checkOnePage(sessionId, topicUrl, { expectText: false, checkImages: false });
  }

  let status = updateCheck.status;
  let reason = updateCheck.reason || '';
  if (status === 'readable' && topicCheck && topicCheck.status !== 'readable') {
    status = topicCheck.status;
    reason = `topic page: ${topicCheck.reason || 'not readable'}`;
  }
  if (accessDenied || /sign-in|access control/i.test(reason)) {
    console.log(JSON.stringify({ status: 'notVerified', accessDenied: true }));
  } else if (access) {
    console.log(JSON.stringify({ status, reason: reason ? 'Protected page did not pass the rendering check.' : '',
      checks: { updatePage: updateCheck.status, topicPage: topicCheck?.status } }));
  } else {
    console.log(JSON.stringify({ status, reason, checks: { updatePage: updateCheck, topicPage: topicCheck } }));
  }
} catch (error) {
  if (accessDenied) console.log(JSON.stringify({ status: 'notVerified', accessDenied: true }));
  else if (access) console.log(JSON.stringify({ status: 'notVerified', reason: 'Protected page check failed.' }));
  else console.log(JSON.stringify({ status: 'notVerified', reason: `Browser check could not run (${String(error.message || error).slice(0, 200)}).`, checks: {} }));
} finally {
  try { ws?.close(); } catch {}
  chrome.kill('SIGKILL');
}
