// Mobile status polling endpoint.
//   GET /api/ops/status?ids=op1,op2,...  (max 50 IDs)
// Returns minimal receipt metadata only (never raw note bodies or sample values).

import { json } from '../../_lib/access.js';

const MAX_IDS = 50;
const OPERATION_ID = /^[A-Za-z0-9-]{8,64}$/;

function sanitizeReceipt(raw) {
  if (!raw) return null;
  let parsed;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return null;
  }
  if (!parsed || typeof parsed !== 'object') return null;
  const minimal = {};
  if (typeof parsed.reason_code === 'string') minimal.reason_code = parsed.reason_code;
  if (typeof parsed.message === 'string') minimal.message = parsed.message;
  if (typeof parsed.applied_at === 'string') minimal.applied_at = parsed.applied_at;
  if (typeof parsed.desktop_version === 'string') minimal.desktop_version = parsed.desktop_version;
  if (parsed.compacted === true) minimal.compacted = true;
  return minimal;
}

export async function onRequestGet({ request, env }) {
  const url = new URL(request.url);
  const idsParam = url.searchParams.get('ids') ?? '';
  const ids = idsParam
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean);

  if (ids.length === 0) {
    return json({ error: 'ids query parameter is required.' }, { status: 400 });
  }
  if (ids.length > MAX_IDS) {
    return json({ error: `At most ${MAX_IDS} operation IDs may be queried per request.` }, { status: 400 });
  }
  if (ids.some((id) => !OPERATION_ID.test(id))) {
    return json({ error: 'Invalid operation_id in ids.' }, { status: 400 });
  }

  const placeholders = ids.map((_, idx) => `?${idx + 1}`).join(', ');
  const { results } = await env.NOTE_DB.prepare(
    `SELECT operation_id, status, receipt_json, updated_at
     FROM pending_operations
     WHERE operation_id IN (${placeholders})`,
  )
    .bind(...ids)
    .all();

  const operations = (results ?? []).map((row) => ({
    operation_id: row.operation_id,
    status: row.status,
    receipt: sanitizeReceipt(row.receipt_json),
    updated_at: row.updated_at,
  }));

  return json({ operations });
}
