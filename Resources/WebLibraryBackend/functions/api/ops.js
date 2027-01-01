// Unified Mobile operation intake endpoint.
//   POST /api/ops  -> validate envelope + JCS operation_hash, insert idempotently, detect hash conflicts (409).

import { json, readJsonBody, isBrowserSessionRequest } from '../_lib/access.js';
import { computeOperationHash } from '../_lib/jcs.js';
import { MAX_PHOTO_BYTES, PHOTO_KIND, claimUploadForOperation } from '../_lib/photos.js';

const MAX_BODY_BYTES = 64 * 1024;
const OPERATION_ID = /^[A-Za-z0-9-]{8,64}$/;
const OPERATION_HASH = /^sha256:[0-9a-f]{64}$/;
const ALLOWED_KINDS = new Set(['newSample', 'addLayer', 'editGrowth', 'resultSet', 'noteSet', 'starSet', 'researchPlanSet', PHOTO_KIND]);
const ALLOWED_SAMPLE_FLAGS = new Set(['starred', 'paused', 'needAngles']);
const SHA256 = /^[0-9a-f]{64}$/;

function isPlainObject(value) {
  return Boolean(value) && typeof value === 'object' && !Array.isArray(value);
}

function parseJsonSafe(raw) {
  if (!raw) return null;
  try {
    return JSON.parse(raw);
  } catch {
    return null;
  }
}

// attachmentAdd (#263): the photo bytes were uploaded first through PUT /api/ops/attachment.
function photoPayloadError(body) {
  const { target, payload } = body;
  if (typeof target.sample_uid !== 'string' || target.sample_uid.trim().length === 0) {
    return 'target.sample_uid is required.';
  }
  if (typeof payload.sha256 !== 'string' || !SHA256.test(payload.sha256)) {
    return 'payload.sha256 must be 64 lowercase hex characters.';
  }
  if (!Number.isInteger(payload.byte_size) || payload.byte_size < 1 || payload.byte_size > MAX_PHOTO_BYTES) {
    return `payload.byte_size must be 1..${MAX_PHOTO_BYTES}.`;
  }
  if (typeof payload.original_filename !== 'string' || payload.original_filename.length === 0
      || payload.original_filename.length > 255) {
    return 'payload.original_filename must be 1..255 characters.';
  }
  if (payload.caption !== undefined && (typeof payload.caption !== 'string' || payload.caption.length > 2000)) {
    return 'payload.caption must be a string of at most 2000 characters.';
  }
  if (payload.taken_at !== undefined && typeof payload.taken_at !== 'string') {
    return 'payload.taken_at must be a string.';
  }
  return null;
}

export async function onRequestPost({ request, env }) {
  const parsed = await readJsonBody(request, MAX_BODY_BYTES);
  if (!parsed.ok) {
    return json({ error: parsed.error }, { status: parsed.status });
  }
  const body = parsed.value;

  if (typeof body.operation_id !== 'string' || !OPERATION_ID.test(body.operation_id)) {
    return json({ error: 'operation_id must be 8..64 alphanumeric/hyphen characters.' }, { status: 400 });
  }
  if (typeof body.kind !== 'string' || !ALLOWED_KINDS.has(body.kind)) {
    return json({ error: 'Unsupported operation kind.' }, { status: 400 });
  }
  if (body.schema_version !== 1) {
    return json({ error: 'schema_version must be 1.' }, { status: 400 });
  }
  if (typeof body.target_library_id !== 'string' || body.target_library_id.trim().length === 0) {
    return json({ error: 'target_library_id is required.' }, { status: 400 });
  }
  if (!isPlainObject(body.target) || !isPlainObject(body.baseline) || !isPlainObject(body.payload)) {
    return json({ error: 'target, baseline, and payload must be JSON objects.' }, { status: 400 });
  }
  if (body.kind === 'starSet') {
    if (!isBrowserSessionRequest(request) || request.headers.get('Origin') !== new URL(request.url).origin) {
      return json({ error: 'Use the signed-in Library page.' }, { status: 403 });
    }
    const targetKeys = Object.keys(body.target);
    const payloadKeys = Object.keys(body.payload);
    if (targetKeys.length !== 1 || typeof body.target.sample_uid !== 'string' || body.target.sample_uid.trim().length === 0) {
      return json({ error: 'target.sample_uid is required.' }, { status: 400 });
    }
    if (Object.keys(body.baseline).length !== 0) {
      return json({ error: 'baseline must be empty for sample flags.' }, { status: 400 });
    }
    if (payloadKeys.length < 1 || payloadKeys.length > 3
        || !payloadKeys.every((key) => ALLOWED_SAMPLE_FLAGS.has(key) && typeof body.payload[key] === 'boolean')) {
      return json({ error: 'payload must contain 1..3 boolean flags from starred, paused, needAngles.' }, { status: 400 });
    }
  }
  if (body.kind === 'researchPlanSet') {
    if (!isBrowserSessionRequest(request) || request.headers.get('Origin') !== new URL(request.url).origin) {
      return json({ error: 'Use the signed-in Research page.' }, { status: 403 });
    }
    const { markdown } = body.payload;
    const { revision } = body.baseline;
    if (typeof revision !== 'string' || !/^(0|[1-9]\d{0,8})$/.test(revision)
        || typeof markdown !== 'string' || !markdown.trim() || new TextEncoder().encode(markdown).length > 12288
        || Object.keys(body.target).length || Object.keys(body.payload).length !== 1 || Object.keys(body.baseline).length !== 1) {
      return json({ error: 'Provide the base revision and 1–12288 bytes of Markdown.' }, { status: 400 });
    }
  }
  if (typeof body.operation_hash !== 'string' || !OPERATION_HASH.test(body.operation_hash)) {
    return json({ error: 'operation_hash must be sha256:<64-hex>.' }, { status: 400 });
  }

  let expectedHash;
  try {
    expectedHash = await computeOperationHash(body);
  } catch (error) {
    return json({ error: `Cannot canonicalize operation: ${error.message}` }, { status: 400 });
  }
  if (expectedHash !== body.operation_hash) {
    return json(
      { error: 'operation_hash does not match JCS canonical digest.', operation_id: body.operation_id },
      { status: 400 },
    );
  }

  if (body.kind === PHOTO_KIND) {
    const payloadError = photoPayloadError(body);
    if (payloadError) {
      return json({ error: payloadError }, { status: 400 });
    }
    // A retry of an operation that already exists is answered below without needing the upload
    // (Desktop may already have filed the photo and the cloud deleted its bytes).
    const { results: known } = await env.NOTE_DB.prepare(
      'SELECT 1 AS present FROM pending_operations WHERE operation_id = ?1',
    )
      .bind(body.operation_id)
      .all();
    if (!known?.length) {
      const claimed = await claimUploadForOperation(
        env.NOTE_DB, body.operation_id, body.payload.sha256, body.payload.byte_size,
      ).catch(() => false);
      if (!claimed) {
        return json({ error: 'photo_not_uploaded', operation_id: body.operation_id }, { status: 409 });
      }
    }
  }

  const now = new Date().toISOString();
  const storedEnvelope = JSON.stringify({
    operation_id: body.operation_id,
    kind: body.kind,
    schema_version: body.schema_version,
    target_library_id: body.target_library_id,
    target: body.target,
    baseline: body.baseline,
    payload: body.payload,
    operation_hash: body.operation_hash,
    client_created_at: typeof body.client_created_at === 'string' ? body.client_created_at : now,
  });

  const insertResult = await env.NOTE_DB.prepare(
    `INSERT OR IGNORE INTO pending_operations (
       operation_id, kind, schema_version, target_library_id,
       payload_json, operation_hash, status, receipt_json,
       created_at, updated_at
     ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, 'accepted', NULL, ?7, ?7)`,
  )
    .bind(
      body.operation_id,
      body.kind,
      body.schema_version,
      body.target_library_id,
      storedEnvelope,
      body.operation_hash,
      now,
    )
    .run();

  if (Number(insertResult.meta?.changes ?? 0) === 1) {
    return json(
      {
        operation_id: body.operation_id,
        status: 'accepted',
        received_at: now,
      },
      { status: 201 },
    );
  }

  const { results } = await env.NOTE_DB.prepare(
    `SELECT operation_hash, status, receipt_json, created_at, updated_at
     FROM pending_operations WHERE operation_id = ?1`,
  )
    .bind(body.operation_id)
    .all();

  const existing = results?.[0];
  if (!existing) {
    return json({ error: 'Concurrent operation lookup failed.' }, { status: 500 });
  }

  if (existing.operation_hash !== body.operation_hash) {
    return json(
      {
        error: 'operation_id_hash_mismatch',
        operation_id: body.operation_id,
      },
      { status: 409 },
    );
  }

  return json(
    {
      operation_id: body.operation_id,
      status: existing.status,
      receipt: parseJsonSafe(existing.receipt_json),
      duplicate: true,
      received_at: existing.created_at,
      updated_at: existing.updated_at,
    },
    { status: 200 },
  );
}
