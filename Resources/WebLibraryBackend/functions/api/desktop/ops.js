// Desktop pickup endpoint (Service Auth only).
//   GET /api/desktop/ops?status=accepted,held

import { json, requireDesktopServiceAuth } from '../../_lib/access.js';

const ALLOWED_STATUSES = new Set(['accepted', 'held', 'applied', 'rejected', 'discarded']);

function parseJsonSafe(raw) {
  if (!raw) return null;
  try {
    return JSON.parse(raw);
  } catch {
    return null;
  }
}

export async function onRequestGet({ request, env }) {
  const authError = await requireDesktopServiceAuth(request, env);
  if (authError) return authError;

  const url = new URL(request.url);
  const statusParam = url.searchParams.get('status') ?? 'accepted,held';
  const statuses = statusParam
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean);

  if (statuses.length === 0 || statuses.some((s) => !ALLOWED_STATUSES.has(s))) {
    return json({ error: 'Invalid status filter.' }, { status: 400 });
  }

  const placeholders = statuses.map((_, idx) => `?${idx + 1}`).join(', ');
  const { results } = await env.NOTE_DB.prepare(
    `SELECT operation_id, kind, schema_version, target_library_id,
            payload_json, operation_hash, status, receipt_json,
            created_at, updated_at, acked_at
     FROM pending_operations
     WHERE status IN (${placeholders})
     ORDER BY created_at, operation_id`,
  )
    .bind(...statuses)
    .all();

  const operations = (results ?? []).map((row) => ({
    operation_id: row.operation_id,
    kind: row.kind,
    schema_version: row.schema_version,
    target_library_id: row.target_library_id,
    operation_hash: row.operation_hash,
    status: row.status,
    envelope: parseJsonSafe(row.payload_json),
    receipt: parseJsonSafe(row.receipt_json),
    created_at: row.created_at,
    updated_at: row.updated_at,
    acked_at: row.acked_at,
  }));

  return json({ operations });
}
