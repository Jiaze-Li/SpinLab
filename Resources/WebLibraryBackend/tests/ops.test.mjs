// Run with: node --test tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { computeOperationHash } from '../functions/_lib/jcs.js';
import { compactTerminalOperations } from '../functions/_lib/retention.js';
import { onRequestPost as postOp } from '../functions/api/ops.js';
import { onRequestGet as getStatus } from '../functions/api/ops/status.js';
import { onRequestGet as getDesktopOps } from '../functions/api/desktop/ops.js';
import { onRequestPost as postDesktopAck } from '../functions/api/desktop/ops/ack.js';
import { onRequestGet as getDesktopSamples, onRequestPut as putDesktopSamples } from '../functions/api/desktop/samples.js';
import { onRequestPut as putLegacySamples } from '../functions/api/samples.js';

function makeEnv() {
  const db = new DatabaseSync(':memory:');
  db.exec(readFileSync(new URL('../migrations/0002_pending_samples.sql', import.meta.url), 'utf8'));
  db.exec(readFileSync(new URL('../migrations/0003_pending_operations.sql', import.meta.url), 'utf8'));
  return {
    DESKTOP_SERVICE_CLIENT_IDS: 'desktop-svc-1',
    DESKTOP_SERVICE_CLIENT_SECRETS: 'secret-value',
    NOTE_DB: {
      prepare(sql) {
        let params = [];
        const statement = db.prepare(sql);
        const api = {
          bind(...values) {
            params = values;
            return api;
          },
          async run() {
            const info = statement.run(...params);
            return { meta: { changes: Number(info.changes) } };
          },
          async all() {
            return { results: statement.all(...params) };
          },
        };
        return api;
      },
    },
    _db: db,
  };
}

const DESKTOP_HEADERS = {
  'CF-Access-Client-Id': 'desktop-svc-1',
  'CF-Access-Client-Secret': 'secret-value',
};

const BROWSER_HEADERS = {
  'Cf-Access-Authenticated-User-Email': 'researcher@example.com',
};

async function makeOp(overrides = {}) {
  const base = {
    operation_id: 'op-11111111-aaaa-4bbb-8ccc-111111111111',
    kind: 'newSample',
    schema_version: 1,
    target_library_id: 'lib-uuid-1',
    target: { batch_id: 'PN200' },
    baseline: { publish_version: 'pub_1' },
    payload: { batch: 'PN200', growthMaterial: 'SRO', substrateMaterial: 'STO', substrateOrientation: '001' },
    client_created_at: '2026-12-03T12:00:00Z',
    ...overrides,
  };
  base.operation_hash = overrides.operation_hash ?? (await computeOperationHash(base));
  return base;
}

test('POST /api/ops inserts new op, deduplicates identical retry, and rejects hash mismatch with 409', async () => {
  const env = makeEnv();
  const op = await makeOp();

  const res1 = await postOp({
    env,
    request: new Request('https://x/api/ops', { method: 'POST', body: JSON.stringify(op) }),
  });
  assert.equal(res1.status, 201);
  const body1 = await res1.json();
  assert.equal(body1.status, 'accepted');

  // Exact retry -> 200 duplicate
  const res2 = await postOp({
    env,
    request: new Request('https://x/api/ops', { method: 'POST', body: JSON.stringify(op) }),
  });
  assert.equal(res2.status, 200);
  const body2 = await res2.json();
  assert.equal(body2.duplicate, true);
  assert.equal(body2.status, 'accepted');

  // Same operation_id, same payload, different target_library_id -> distinct hash -> 409 Conflict
  const mutated = await makeOp({
    operation_id: op.operation_id,
    target_library_id: 'lib-uuid-OTHER',
    payload: op.payload,
  });
  assert.notEqual(mutated.operation_hash, op.operation_hash);
  const res3 = await postOp({
    env,
    request: new Request('https://x/api/ops', { method: 'POST', body: JSON.stringify(mutated) }),
  });
  assert.equal(res3.status, 409);
  assert.equal((await res3.json()).error, 'operation_id_hash_mismatch');
});

test('POST /api/ops rejects oversized payload (413) and JCS hash mismatch (400)', async () => {
  const env = makeEnv();
  const oversized = 'x'.repeat(65 * 1024);
  const res413 = await postOp({
    env,
    request: new Request('https://x/api/ops', { method: 'POST', body: JSON.stringify({ big: oversized }) }),
  });
  assert.equal(res413.status, 413);

  const badHash = await makeOp({ operation_hash: 'sha256:' + '0'.repeat(64) });
  const res400 = await postOp({
    env,
    request: new Request('https://x/api/ops', { method: 'POST', body: JSON.stringify(badHash) }),
  });
  assert.equal(res400.status, 400);
});

test('Desktop endpoints reject browser sessions and unauthenticated callers with 403', async () => {
  const env = makeEnv();
  const checks = [
    getDesktopOps({ env, request: new Request('https://x/api/desktop/ops', { headers: BROWSER_HEADERS }) }),
    getDesktopOps({ env, request: new Request('https://x/api/desktop/ops') }),
    postDesktopAck({
      env,
      request: new Request('https://x/api/desktop/ops/ack', {
        method: 'POST',
        headers: BROWSER_HEADERS,
        body: JSON.stringify({ operation_id: 'op-11111111', status: 'applied' }),
      }),
    }),
    getDesktopSamples({ env, request: new Request('https://x/api/desktop/samples', { headers: BROWSER_HEADERS }) }),
    putDesktopSamples({
      env,
      request: new Request('https://x/api/desktop/samples', {
        method: 'PUT',
        headers: BROWSER_HEADERS,
        body: JSON.stringify({ submission_id: 'sub-11111111' }),
      }),
    }),
    putLegacySamples({
      env,
      request: new Request('https://x/api/samples', {
        method: 'PUT',
        headers: BROWSER_HEADERS,
        body: JSON.stringify({ submission_id: 'sub-11111111' }),
      }),
    }),
  ];
  for (const p of checks) {
    const res = await p;
    assert.equal(res.status, 403);
  }

  // Arbitrary non-empty client headers with wrong secret -> 403
  const badSecretRes = await getDesktopOps({
    env,
    request: new Request('https://x/api/desktop/ops', {
      headers: { 'CF-Access-Client-Id': 'desktop-svc-1', 'CF-Access-Client-Secret': 'wrong-secret' },
    }),
  });
  assert.equal(badSecretRes.status, 403);

  // Unconfigured server -> fail-closed 503
  const unconfiguredRes = await getDesktopOps({
    env: { NOTE_DB: env.NOTE_DB },
    request: new Request('https://x/api/desktop/ops', { headers: DESKTOP_HEADERS }),
  });
  assert.equal(unconfiguredRes.status, 503);
});

test('Desktop endpoints verify RS256 Cloudflare Access JWT signature, aud, exp, and reject browser/forged JWTs', async () => {
  const env = makeEnv();
  const keyPair = await crypto.subtle.generateKey(
    { name: 'RSASSA-PKCS1-v1_5', modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: 'SHA-256' },
    true,
    ['sign', 'verify'],
  );
  const publicJwk = await crypto.subtle.exportKey('jwk', keyPair.publicKey);
  publicJwk.kid = 'k1';
  env.CF_ACCESS_AUD = 'spinlab-aud-1';
  env.CF_ACCESS_JWKS_JSON = JSON.stringify({ keys: [publicJwk] });

  const b64url = (obj) => Buffer.from(JSON.stringify(obj)).toString('base64url');
  const signJwt = async (payload, key = keyPair.privateKey) => {
    const header = b64url({ alg: 'RS256', typ: 'JWT', kid: 'k1' });
    const body = b64url(payload);
    const sig = await crypto.subtle.sign('RSASSA-PKCS1-v1_5', key, new TextEncoder().encode(`${header}.${body}`));
    return `${header}.${body}.${Buffer.from(sig).toString('base64url')}`;
  };

  const now = Math.floor(Date.now() / 1000);
  // Valid service JWT (no email, matching aud, future exp) -> 200
  const validJwt = await signJwt({ aud: ['spinlab-aud-1'], common_name: 'desktop-svc-1', exp: now + 300 });
  const okRes = await getDesktopOps({
    env,
    request: new Request('https://x/api/desktop/ops', { headers: { 'Cf-Access-Jwt-Assertion': validJwt } }),
  });
  assert.equal(okRes.status, 200);

  // Forged signature -> 403
  const forgedJwt = validJwt.slice(0, -4) + 'AAAA';
  const forgedRes = await getDesktopOps({
    env,
    request: new Request('https://x/api/desktop/ops', { headers: { 'Cf-Access-Jwt-Assertion': forgedJwt } }),
  });
  assert.equal(forgedRes.status, 403);

  // Signed browser user JWT (contains email) -> 403
  const browserJwt = await signJwt({ aud: ['spinlab-aud-1'], email: 'user@example.com', exp: now + 300 });
  const browserRes = await getDesktopOps({
    env,
    request: new Request('https://x/api/desktop/ops', { headers: { 'Cf-Access-Jwt-Assertion': browserJwt } }),
  });
  assert.equal(browserRes.status, 403);

  // Expired service JWT -> 403
  const expiredJwt = await signJwt({ aud: ['spinlab-aud-1'], common_name: 'desktop-svc-1', exp: now - 10 });
  const expiredRes = await getDesktopOps({
    env,
    request: new Request('https://x/api/desktop/ops', { headers: { 'Cf-Access-Jwt-Assertion': expiredJwt } }),
  });
  assert.equal(expiredRes.status, 403);
});

test('Desktop pickup, ACK state machine transitions, and status polling', async () => {
  const env = makeEnv();
  const op = await makeOp();
  await postOp({ env, request: new Request('https://x/api/ops', { method: 'POST', body: JSON.stringify(op) }) });

  // Pickup accepted
  const pickup1 = await getDesktopOps({
    env,
    request: new Request('https://x/api/desktop/ops?status=accepted,held', { headers: DESKTOP_HEADERS }),
  });
  assert.equal(pickup1.status, 200);
  const list1 = await pickup1.json();
  assert.equal(list1.operations.length, 1);
  assert.equal(list1.operations[0].operation_id, op.operation_id);

  // accepted -> held
  const ackHeld = await postDesktopAck({
    env,
    request: new Request('https://x/api/desktop/ops/ack', {
      method: 'POST',
      headers: DESKTOP_HEADERS,
      body: JSON.stringify({
        operation_id: op.operation_id,
        status: 'held',
        receipt: { reason_code: 'orderUncertain', message: 'Confirm order on desktop' },
      }),
    }),
  });
  assert.equal(ackHeld.status, 200);

  // Mobile status poll sees held + minimal receipt
  const poll1 = await getStatus({
    env,
    request: new Request(`https://x/api/ops/status?ids=${op.operation_id}`),
  });
  assert.equal(poll1.status, 200);
  const pollBody = await poll1.json();
  assert.equal(pollBody.operations[0].status, 'held');
  assert.equal(pollBody.operations[0].receipt.reason_code, 'orderUncertain');

  // held -> applied
  const ackApplied = await postDesktopAck({
    env,
    request: new Request('https://x/api/desktop/ops/ack', {
      method: 'POST',
      headers: DESKTOP_HEADERS,
      body: JSON.stringify({
        operation_id: op.operation_id,
        status: 'applied',
        receipt: { applied_at: '2026-12-03T12:05:00Z', desktop_version: 'v6.16.0' },
      }),
    }),
  });
  assert.equal(ackApplied.status, 200);

  // applied -> applied (idempotent)
  const ackRepeat = await postDesktopAck({
    env,
    request: new Request('https://x/api/desktop/ops/ack', {
      method: 'POST',
      headers: DESKTOP_HEADERS,
      body: JSON.stringify({ operation_id: op.operation_id, status: 'applied' }),
    }),
  });
  assert.equal(ackRepeat.status, 200);
  assert.equal((await ackRepeat.json()).idempotent, true);

  // applied -> discarded (forbidden 409)
  const ackInvalid = await postDesktopAck({
    env,
    request: new Request('https://x/api/desktop/ops/ack', {
      method: 'POST',
      headers: DESKTOP_HEADERS,
      body: JSON.stringify({ operation_id: op.operation_id, status: 'discarded' }),
    }),
  });
  assert.equal(ackInvalid.status, 409);

  // Status poll > 50 IDs -> 400
  const many = Array.from({ length: 51 }, (_, i) => `op-${String(i).padStart(8, '0')}`).join(',');
  const tooMany = await getStatus({ env, request: new Request(`https://x/api/ops/status?ids=${many}`) });
  assert.equal(tooMany.status, 400);
});

test('Post-retention compaction preserves permanent identity for replay and conflict detection', async () => {
  const env = makeEnv();
  const opApplied = await makeOp({ operation_id: 'op-applied-11111111' });
  const opAccepted = await makeOp({ operation_id: 'op-accepted-22222222' });

  await postOp({ env, request: new Request('https://x/api/ops', { method: 'POST', body: JSON.stringify(opApplied) }) });
  await postOp({ env, request: new Request('https://x/api/ops', { method: 'POST', body: JSON.stringify(opAccepted) }) });

  await postDesktopAck({
    env,
    request: new Request('https://x/api/desktop/ops/ack', {
      method: 'POST',
      headers: DESKTOP_HEADERS,
      body: JSON.stringify({
        operation_id: opApplied.operation_id,
        status: 'applied',
        receipt: { applied_at: '2026-12-03T12:00:00Z', desktop_version: 'v6.16.0' },
      }),
    }),
  });

  // Backdate updated_at to simulate retention expiry
  env._db.prepare(`UPDATE pending_operations SET updated_at = '2025-01-01T00:00:00Z'`).run();

  const compacted = await compactTerminalOperations(env.NOTE_DB, '2026-01-01T00:00:00Z');
  assert.equal(compacted, 1); // Only applied is compacted; accepted is untouched

  // Replay same operation_id + same hash -> recognized as already applied
  const replaySame = await postOp({
    env,
    request: new Request('https://x/api/ops', { method: 'POST', body: JSON.stringify(opApplied) }),
  });
  assert.equal(replaySame.status, 200);
  const replayBody = await replaySame.json();
  assert.equal(replayBody.duplicate, true);
  assert.equal(replayBody.status, 'applied');

  // Replay same operation_id + different hash -> 409 Conflict
  const replayDiff = await makeOp({
    operation_id: opApplied.operation_id,
    payload: { batch: 'PN999' },
  });
  const replayConflict = await postOp({
    env,
    request: new Request('https://x/api/ops', { method: 'POST', body: JSON.stringify(replayDiff) }),
  });
  assert.equal(replayConflict.status, 409);
});

import { onRequestGet as readPlan, onRequestPost as suggest } from '../functions/api/research-plan.js';

const planHeaders = { ...BROWSER_HEADERS, Origin: 'https://x' };
const planPost = (body, headers = planHeaders) => ({
  method: 'POST', body: JSON.stringify(body), headers,
});

test('Research Plan shows only the latest applied Markdown per Library, including after retention', async () => {
  const env = makeEnv();
  async function get(library = 'lib-uuid-1') {
    const res = await readPlan({ env, request: new Request('https://x/api/research-plan?library=' + library, { headers: BROWSER_HEADERS }) });
    assert.match(res.headers.get('Cache-Control'), /no-store/);
    return res.json();
  }
  async function edit(revision, markdown, library = 'lib-uuid-1', expected = 201) {
    const op = await makeOp({ operation_id: crypto.randomUUID(), kind: 'researchPlanSet', target: {},
      target_library_id: library, baseline: { revision }, payload: { markdown } });
    const res = await postOp({ env, request: new Request('https://x/api/ops', planPost(op)) });
    assert.equal(res.status, expected);
    return async (status = 'applied') => {
      const ack = await postDesktopAck({ env, request: new Request('https://x/api/desktop/ops/ack',
        planPost({ operation_id: op.operation_id, status }, DESKTOP_HEADERS)) });
      assert.equal(ack.status, 200);
    };
  }
  assert.equal((await readPlan({ env, request: new Request('https://x/') })).status, 403);
  await edit('0', '   ', 'lib', 400);
  await edit('0', '温'.repeat(4097), 'lib', 400);
  await edit('01', 'text', 'lib', 400);
  const apply = await edit('0', '# 1ω');
  assert.equal((await get()).revision, 0);
  await apply();
  assert.equal((await get()).markdown, '# 1ω');
  await (await edit('1', '# 3ω'))();
  await (await edit('1', 'other tab'))('rejected');
  await (await edit('0', 'other Library', 'other'))();
  assert.equal(await compactTerminalOperations(env.NOTE_DB, '2999-01-01'), 1);
  assert.deepEqual(await get(), { revision: 2, markdown: '# 3ω', canDraft: false });
  assert.equal((await get('other')).markdown, 'other Library');
});

test('AI drafting needs explicit configuration, accepts only same-origin browser requests and never queues changes', async () => {
  const env = makeEnv();
  const draft = (headers, instruction = 'Compare angles') => suggest({ env,
    request: new Request('https://x/api/research-plan', planPost({ instruction, markdown: '# 原计划' }, headers)) });
  assert.equal((await draft()).status, 503);
  let answer = { content: '# Edited' };
  let asked;
  env.AI = { run: async (model, input) => {
    asked = { model, ...input };
    if (answer.fails) throw new Error('provider detail');
    return { choices: [{ message: { role: 'assistant', content: answer.content }, finish_reason: answer.reason ?? 'stop' }],
      usage: { completion_tokens: answer.tokens ?? 20 } };
  } };
  assert.equal((await draft(BROWSER_HEADERS)).status, 403);
  assert.equal((await draft(planHeaders, '')).status, 400);
  assert.deepEqual(await (await draft()).json(), { markdown: '# Edited' });
  assert.match(asked.model, /qwen/);
  assert.equal(JSON.parse(asked.messages[1].content).markdown, '# 原计划');
  assert.ok(asked.max_completion_tokens >= 4096);
  assert.equal(asked.chat_template_kwargs.enable_thinking, false);
  // Thinking text and a fence around the whole answer are not part of the plan; a fence inside it is.
  answer = { content: '<think>\nhm\n</think>\n\n```markdown\n# 计划\n\n```\nx\n```\n```' };
  assert.deepEqual(await (await draft()).json(), { markdown: '# 计划\n\n```\nx\n```' });
  // A text that was cut or stopped, an empty one, one over the plan's size, open thinking, an unknown answer
  // shape and a failed call are not offered, and nothing of the provider's error comes back.
  for (const bad of [{ content: '# Cut', reason: 'length' }, { content: '# Cut', tokens: 4096 }, { content: ' ' },
    { content: '温'.repeat(4097) }, { content: null },
    { content: '# Part', reason: 'content_filter' }, { content: '<think>\nhm' }, { fails: true }]) {
    answer = bad;
    const refused = await draft();
    assert.equal(refused.status, 502);
    assert.doesNotMatch(await refused.text(), /provider detail/);
  }
  assert.equal(env._db.prepare('SELECT COUNT(*) n FROM pending_operations').get().n, 0);
});

test('POST /api/ops allows starSet flags only for same-origin signed-in browser sessions', async () => {
  const env = makeEnv();
  const postFlag = async (payload, overrides = {}, headers = planHeaders) => {
    const op = await makeOp({
      operation_id: crypto.randomUUID(),
      kind: 'starSet',
      target: { sample_uid: 'smp_12345' },
      baseline: {},
      payload,
      ...overrides,
    });
    const res = await postOp({ env, request: new Request('https://x/api/ops', planPost(op, headers)) });
    return { op, res };
  };

  // Unauthorized / cross-origin / desktop token rejected with 403
  assert.equal((await postFlag({ starred: true }, {}, {})).res.status, 403);
  assert.equal((await postFlag({ paused: true }, {}, BROWSER_HEADERS)).res.status, 403);
  assert.equal((await postFlag({ needAngles: true }, {}, { ...BROWSER_HEADERS, Origin: 'https://evil.example' })).res.status, 403);
  assert.equal((await postFlag({ starred: true }, {}, DESKTOP_HEADERS)).res.status, 403);

  // Invalid payloads/targets/baselines rejected with 400
  assert.equal((await postFlag({})).res.status, 400);
  assert.equal((await postFlag({ foo: true })).res.status, 400);
  assert.equal((await postFlag({ paused: 'yes' })).res.status, 400);
  assert.equal((await postFlag({ starred: true }, { target: {} })).res.status, 400);
  assert.equal((await postFlag({ starred: true }, { baseline: { a: 1 } })).res.status, 400);

  // Valid flags succeed (201) and identical replay deduplicates (200)
  const first = await postFlag({ starred: true });
  assert.equal(first.res.status, 201);
  assert.equal((await postFlag({ paused: true })).res.status, 201);
  assert.equal((await postFlag({ needAngles: true })).res.status, 201);
  assert.equal((await postFlag({ starred: false, paused: false, needAngles: false })).res.status, 201);

  const dup = await postOp({ env, request: new Request('https://x/api/ops', planPost(first.op, planHeaders)) });
  assert.equal(dup.status, 200);
  assert.equal((await dup.json()).duplicate, true);
});
