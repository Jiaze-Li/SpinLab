// New Samples the phone submitted that SpinLab has not filed yet, for the phone's "Awaiting SpinLab" rows.
//   GET /api/ops/pending-samples -> { submissions: [{ operation_id, status, received_at, fields }] }
// Reads the unified queue (pending_operations), so every phone sees the same list. Only the fields
// needed to name the Sample are returned.

import { json } from '../../_lib/access.js';

const MAX_ROWS = 200;

function nameFields(envelope) {
  const payload = envelope?.payload ?? {};
  const pick = (sub) => ({ material: sub?.material ?? null, orientation: sub?.orientation ?? null });
  return {
    batch: payload.batch ?? envelope?.target?.batch_id ?? null,
    substrateMaterial: payload.substrateMaterial ?? null,
    substrateOrientation: payload.substrateOrientation ?? null,
    extraSubstrates: Array.isArray(payload.extraSubstrates) ? payload.extraSubstrates.map(pick) : [],
  };
}

export async function onRequestGet({ env }) {
  const { results } = await env.NOTE_DB.prepare(
    `SELECT operation_id, status, payload_json, created_at
     FROM pending_operations
     WHERE kind = 'newSample' AND status IN ('accepted', 'held')
     ORDER BY created_at, operation_id
     LIMIT ?1`,
  )
    .bind(MAX_ROWS)
    .all();
  const submissions = (results ?? []).map((row) => {
    let envelope = null;
    try {
      envelope = JSON.parse(row.payload_json);
    } catch {
      envelope = null;
    }
    return { operation_id: row.operation_id, status: row.status, received_at: row.created_at, fields: nameFields(envelope) };
  });
  return json({ submissions }, { headers: { 'Cache-Control': 'no-store' } });
}
