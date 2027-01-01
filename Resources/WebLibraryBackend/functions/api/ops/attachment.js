// Phone photo upload (#263).
//   PUT /api/ops/attachment?operation_id=<id>&sha256=<64 hex>&byte_size=<n>   body: the photo bytes, as taken
// Stores the bytes in the private R2 bucket under the operation id. The phone then submits the
// attachmentAdd operation through POST /api/ops; until that succeeds the photo is not "sent".
// Retrying the same upload is safe: the second call answers duplicate without storing twice.

import { json } from '../../_lib/access.js';
import {
  MAX_PHOTO_BYTES,
  detectMediaType,
  findUpload,
  heldBytes,
  photoKey,
  sha256Hex,
  stagingCapBytes,
  sweepPhotoStaging,
} from '../../_lib/photos.js';

const OPERATION_ID = /^[A-Za-z0-9-]{8,64}$/;
const SHA256 = /^[0-9a-f]{64}$/;

function background(context, promise) {
  const guarded = promise.catch(() => 0);
  if (typeof context.waitUntil === 'function') context.waitUntil(guarded);
  return guarded;
}

export async function onRequestPut(context) {
  const { request, env } = context;
  const url = new URL(request.url);
  const operationId = url.searchParams.get('operation_id') ?? '';
  const sha256 = (url.searchParams.get('sha256') ?? '').toLowerCase();
  const byteSize = Number(url.searchParams.get('byte_size'));

  if (!OPERATION_ID.test(operationId)) {
    return json({ error: 'operation_id must be 8..64 alphanumeric/hyphen characters.' }, { status: 400 });
  }
  if (!SHA256.test(sha256)) {
    return json({ error: 'sha256 must be 64 lowercase hex characters.' }, { status: 400 });
  }
  if (!Number.isInteger(byteSize) || byteSize < 1) {
    return json({ error: 'byte_size must be a positive integer.' }, { status: 400 });
  }
  if (byteSize > MAX_PHOTO_BYTES) {
    return json({ error: 'photo_too_large', max_bytes: MAX_PHOTO_BYTES }, { status: 413 });
  }
  if (!env.PHOTO_BUCKET) {
    return json({ error: 'photo_storage_unavailable' }, { status: 503 });
  }

  let existing = await findUpload(env.NOTE_DB, operationId);
  if (existing && existing.release_reason === 'orphan') {
    // The upload sat for ORPHAN_AFTER_DAYS without an operation and was released. Clear it and take
    // this upload as a new one, so a late retry from the phone stores its bytes instead of being told
    // they are already done.
    await env.PHOTO_BUCKET.delete(existing.r2_key);
    await env.NOTE_DB.prepare("DELETE FROM attachment_uploads WHERE operation_id = ?1 AND release_reason = 'orphan'")
      .bind(operationId).run();
    existing = null;
  }
  if (existing) {
    if (existing.sha256 !== sha256 || Number(existing.byte_size) !== byteSize) {
      return json({ error: 'operation_id_hash_mismatch', operation_id: operationId }, { status: 409 });
    }
    if (existing.released_at) {
      // Desktop already finished with this photo; nothing to store again.
      return json({ operation_id: operationId, status: 'released', duplicate: true });
    }
    if (await env.PHOTO_BUCKET.head(existing.r2_key)) {
      return json({ operation_id: operationId, status: 'uploaded', duplicate: true });
    }
    // The row exists but its object is gone; store the bytes again below.
  } else {
    const declared = Number(request.headers.get('Content-Length'));
    if (Number.isFinite(declared) && declared > MAX_PHOTO_BYTES) {
      return json({ error: 'photo_too_large', max_bytes: MAX_PHOTO_BYTES }, { status: 413 });
    }
    const cap = stagingCapBytes(env);
    if ((await heldBytes(env.NOTE_DB)) + byteSize > cap) {
      // Only new photos wait; other submissions are not affected.
      background(context, sweepPhotoStaging(env));
      return json({ error: 'photo_storage_full', cap_bytes: cap }, { status: 507 });
    }
  }

  const buffer = await request.arrayBuffer().catch(() => null);
  if (buffer === null) {
    return json({ error: 'Invalid request body.' }, { status: 400 });
  }
  if (buffer.byteLength !== byteSize) {
    return json({ error: 'photo_size_mismatch', received_bytes: buffer.byteLength }, { status: 400 });
  }
  const mediaType = detectMediaType(new Uint8Array(buffer, 0, Math.min(buffer.byteLength, 16)));
  if (!mediaType) {
    return json({ error: 'unsupported_photo_type' }, { status: 415 });
  }
  if ((await sha256Hex(buffer)) !== sha256) {
    return json({ error: 'photo_hash_mismatch' }, { status: 400 });
  }

  const key = photoKey(operationId);
  await env.PHOTO_BUCKET.put(key, buffer, { httpMetadata: { contentType: mediaType }, sha256 });

  const now = new Date().toISOString();
  if (existing) {
    const updated = await env.NOTE_DB.prepare(
      `UPDATE attachment_uploads SET r2_key = ?2, updated_at = ?3
       WHERE operation_id = ?1 AND released_at IS NULL`,
    ).bind(operationId, key, now).run();
    if (Number(updated.meta?.changes ?? 0) !== 1) {
      // Released while this upload ran; the new copy is not needed.
      await env.PHOTO_BUCKET.delete(key);
      return json({ operation_id: operationId, status: 'released', duplicate: true });
    }
  } else {
    const inserted = await env.NOTE_DB.prepare(
      `INSERT OR IGNORE INTO attachment_uploads
         (operation_id, r2_key, sha256, byte_size, media_type, created_at, updated_at)
       VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?6)`,
    )
      .bind(operationId, key, sha256, byteSize, mediaType, now)
      .run();
    if (Number(inserted.meta?.changes ?? 0) !== 1) {
      // A concurrent upload with the same operation id won; it must be the same bytes.
      const raced = await findUpload(env.NOTE_DB, operationId);
      // This copy is not the one on record, so drop it.
      await env.PHOTO_BUCKET.delete(key);
      if (!raced || raced.sha256 !== sha256 || Number(raced.byte_size) !== byteSize) {
        return json({ error: 'operation_id_hash_mismatch', operation_id: operationId }, { status: 409 });
      }
      return json({ operation_id: operationId, status: 'uploaded', duplicate: true });
    }
  }

  background(context, sweepPhotoStaging(env));
  return json({ operation_id: operationId, status: 'uploaded', media_type: mediaType }, { status: 201 });
}
