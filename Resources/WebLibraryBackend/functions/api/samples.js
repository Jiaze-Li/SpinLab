// Phone-submitted new samples waiting for SpinLab to collect them.
//   POST /api/samples  {submission_id, fields}  phone: store one submission (repeats are ignored)
//   GET  /api/samples                           SpinLab: list submissions not yet received
//   PUT  /api/samples  {submission_id}          SpinLab: mark one submission received
// Browser sessions are rejected from PUT /api/samples so phones cannot forge ACKs.

import { requireDesktopServiceAuth } from '../_lib/access.js';

const MAX_BODY_BYTES = 16 * 1024;
const SUBMISSION_ID = /^[A-Za-z0-9-]{8,64}$/;
const REQUIRED_TEXT_FIELDS = ['batch', 'growthMaterial', 'substrateMaterial', 'substrateOrientation'];

function json(body, init = {}) {
  const headers = new Headers(init.headers);
  headers.set('Content-Type', 'application/json; charset=utf-8');
  return new Response(JSON.stringify(body), { ...init, headers });
}

async function readJson(request) {
  // The limit is in bytes, not characters: multibyte text counts for what it really weighs.
  const declared = Number(request.headers.get('Content-Length'));
  if (Number.isFinite(declared) && declared > MAX_BODY_BYTES) {
    return null;
  }
  const buffer = await request.arrayBuffer().catch(() => null);
  if (buffer === null || buffer.byteLength > MAX_BODY_BYTES) {
    return null;
  }
  const text = new TextDecoder().decode(buffer);
  try {
    const value = JSON.parse(text);
    return value && typeof value === 'object' && !Array.isArray(value) ? value : null;
  } catch {
    return null;
  }
}

function validSubmissionId(value) {
  return typeof value === 'string' && SUBMISSION_ID.test(value);
}

function validFields(fields) {
  if (!fields || typeof fields !== 'object' || Array.isArray(fields)) {
    return false;
  }
  return REQUIRED_TEXT_FIELDS.every(
    (key) => typeof fields[key] === 'string' && fields[key].trim().length > 0,
  );
}

export async function onRequestPost({ request, env }) {
  const payload = await readJson(request);
  if (!payload) {
    return json({ error: 'Invalid JSON body.' }, { status: 400 });
  }
  if (!validSubmissionId(payload.submission_id)) {
    return json({ error: 'submission_id is required.' }, { status: 400 });
  }
  if (!validFields(payload.fields)) {
    return json(
      { error: 'fields must include batch, growthMaterial, substrateMaterial and substrateOrientation.' },
      { status: 400 },
    );
  }

  // A repeated submission (phone resend) keeps the first row untouched and still answers "submitted".
  const result = await env.NOTE_DB.prepare(
    `INSERT OR IGNORE INTO pending_samples (submission_id, payload, created_at)
     VALUES (?1, ?2, ?3)`,
  )
    .bind(payload.submission_id, JSON.stringify(payload.fields), new Date().toISOString())
    .run();

  return json({
    submission_id: payload.submission_id,
    status: 'submitted',
    duplicate: result.meta?.changes === 0,
  });
}

export async function onRequestGet({ env }) {
  const { results } = await env.NOTE_DB.prepare(
    `SELECT submission_id, payload, created_at FROM pending_samples
     WHERE received_at IS NULL ORDER BY created_at, submission_id`,
  ).all();

  const submissions = [];
  for (const row of results ?? []) {
    let fields = null;
    try {
      fields = JSON.parse(row.payload);
    } catch {
      fields = null;
    }
    submissions.push({ submission_id: row.submission_id, created_at: row.created_at, fields });
  }
  return json({ submissions });
}

export async function onRequestPut({ request, env }) {
  const authError = await requireDesktopServiceAuth(request, env);
  if (authError) return authError;
  const payload = await readJson(request);
  if (!payload || !validSubmissionId(payload.submission_id)) {
    return json({ error: 'submission_id is required.' }, { status: 400 });
  }
  // The row stays (marked received) so a late phone resend of the same id cannot create the sample again.
  const result = await env.NOTE_DB.prepare(
    `UPDATE pending_samples SET received_at = COALESCE(received_at, ?2) WHERE submission_id = ?1`,
  )
    .bind(payload.submission_id, new Date().toISOString())
    .run();
  if (result.meta?.changes === 0) {
    return json({ error: 'Unknown submission_id.' }, { status: 404 });
  }
  return json({ submission_id: payload.submission_id, status: 'received' });
}
