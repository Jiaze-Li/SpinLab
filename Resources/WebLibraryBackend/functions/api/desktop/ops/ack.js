// Desktop ACK endpoint (Service Auth only).
//   POST /api/desktop/ops/ack  { operation_id, status, receipt }
// Allowed transitions:
//   accepted -> applied | held | rejected | discarded
//   held     -> applied | held | rejected | discarded
//   applied | rejected | discarded -> same terminal status (idempotent); other status -> 409 Conflict.

import { json, readJsonBody, requireDesktopServiceAuth } from '../../../_lib/access.js';
import { compactTerminalOperations } from '../../../_lib/retention.js';
import { sweepPhotoStaging } from '../../../_lib/photos.js';

const MAX_ACK_BYTES = 16 * 1024;
const RETENTION_DAYS = 30;
const OPERATION_ID = /^[A-Za-z0-9-]{8,64}$/;
const ACK_STATUSES = new Set(['applied', 'held', 'rejected', 'discarded']);
const TERMINAL_STATUSES = new Set(['applied', 'rejected', 'discarded']);

function isTransitionAllowed(fromStatus, toStatus) {
  if (fromStatus === toStatus) return true;
  if (fromStatus === 'accepted') return ACK_STATUSES.has(toStatus);
  if (fromStatus === 'held') return ACK_STATUSES.has(toStatus);
  return false;
}

export async function onRequestPost(context) {
  const { request, env } = context;
  const authError = await requireDesktopServiceAuth(request, env);
  if (authError) return authError;

  const parsed = await readJsonBody(request, MAX_ACK_BYTES);
  if (!parsed.ok) {
    return json({ error: parsed.error }, { status: parsed.status });
  }
  const body = parsed.value;

  if (typeof body.operation_id !== 'string' || !OPERATION_ID.test(body.operation_id)) {
    return json({ error: 'operation_id is required.' }, { status: 400 });
  }
  if (typeof body.status !== 'string' || !ACK_STATUSES.has(body.status)) {
    return json({ error: 'status must be applied, held, rejected, or discarded.' }, { status: 400 });
  }
  if (body.receipt !== undefined && body.receipt !== null && (typeof body.receipt !== 'object' || Array.isArray(body.receipt))) {
    return json({ error: 'receipt must be a JSON object when provided.' }, { status: 400 });
  }

  const { results } = await env.NOTE_DB.prepare(
    `SELECT status, receipt_json, updated_at, acked_at
     FROM pending_operations WHERE operation_id = ?1`,
  )
    .bind(body.operation_id)
    .all();

  const existing = results?.[0];
  if (!existing) {
    return json({ error: 'Unknown operation_id.' }, { status: 404 });
  }

  if (!isTransitionAllowed(existing.status, body.status)) {
    return json(
      {
        error: 'invalid_state_transition',
        operation_id: body.operation_id,
        current_status: existing.status,
        requested_status: body.status,
      },
      { status: 409 },
    );
  }

  if (TERMINAL_STATUSES.has(existing.status) && existing.status === body.status) {
    return json({
      operation_id: body.operation_id,
      status: existing.status,
      idempotent: true,
      acked_at: existing.acked_at,
    });
  }

  const now = new Date().toISOString();
  const receiptJson = body.receipt ? JSON.stringify(body.receipt) : existing.receipt_json;
  const updateResult = await env.NOTE_DB.prepare(
    `UPDATE pending_operations
     SET status = ?2,
         receipt_json = ?3,
         updated_at = ?4,
         acked_at = CASE
           WHEN ?2 IN ('applied', 'rejected', 'discarded') THEN COALESCE(acked_at, ?4)
           ELSE acked_at
         END
     WHERE operation_id = ?1 AND status = ?5`,
  )
    .bind(body.operation_id, body.status, receiptJson, now, existing.status)
    .run();

  if (Number(updateResult.meta?.changes ?? 0) === 0) {
    return json(
      { error: 'Concurrent state transition conflict.', operation_id: body.operation_id },
      { status: 409 },
    );
  }

  const retentionCutoff = new Date(Date.now() - RETENTION_DAYS * 86400_000).toISOString();
  await compactTerminalOperations(env.NOTE_DB, retentionCutoff).catch(() => 0);
  // Photos (#263): delete the bytes of operations Desktop has now finished with. A failure here is
  // retried by the next ACK or upload; the bytes are never deleted before a terminal ACK.
  const sweep = sweepPhotoStaging(env).catch(() => 0);
  if (typeof context.waitUntil === 'function') context.waitUntil(sweep);
  else await sweep;

  return json({
    operation_id: body.operation_id,
    status: body.status,
    updated_at: now,
  });
}
