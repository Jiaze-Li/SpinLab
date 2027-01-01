// Phone photo staging (#263): one private R2 object per attachmentAdd operation.
//
// Rules:
// - The phone uploads the bytes first (PUT /api/ops/attachment), then submits the attachmentAdd
//   operation through the normal POST /api/ops. The operation is only accepted when an upload with
//   the same operation_id, sha256 and byte_size is present, so an accepted photo always has its bytes.
// - Bytes are kept as sent: no compression, no re-encoding.
// - The staging cap (8 GB by default) only limits new photo uploads. Other operation kinds never
//   look at it, and an accepted photo is never dropped because of it or because of time.
// - An object is deleted only after Desktop acknowledges its operation as applied, rejected or
//   discarded, or when an upload never got an operation within ORPHAN_AFTER_DAYS.
// - Deletes are retried: the object goes first and the row is updated after, so a failed row update
//   leaves the row unreleased and the next sweep deletes (again, harmlessly) and records it.

export const MAX_PHOTO_BYTES = 50 * 1024 * 1024;
export const DEFAULT_STAGING_CAP_BYTES = 8 * 1024 * 1024 * 1024;
export const ORPHAN_AFTER_DAYS = 7;
export const PHOTO_KIND = 'attachmentAdd';

export function stagingCapBytes(env) {
  const configured = Number(env.PHOTO_STAGING_CAP_BYTES);
  return Number.isFinite(configured) && configured > 0 ? configured : DEFAULT_STAGING_CAP_BYTES;
}

// Each stored copy gets its own key, so a sweep that deletes an old copy can never remove a newer one
// stored for the same operation id.
export function photoKey(operationId) {
  return `staging/${operationId}/${crypto.randomUUID()}`;
}

// Detects the photo type from its first bytes. Returns null for anything that is not JPEG, PNG or HEIC/HEIF.
export function detectMediaType(bytes) {
  if (bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return 'image/jpeg';
  if (bytes.length >= 8 && bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47
      && bytes[4] === 0x0d && bytes[5] === 0x0a && bytes[6] === 0x1a && bytes[7] === 0x0a) return 'image/png';
  if (bytes.length >= 12) {
    const box = String.fromCharCode(bytes[4], bytes[5], bytes[6], bytes[7]);
    const brand = String.fromCharCode(bytes[8], bytes[9], bytes[10], bytes[11]);
    if (box === 'ftyp' && ['heic', 'heix', 'heim', 'heis', 'hevc', 'hevx', 'mif1', 'msf1'].includes(brand)) {
      return 'image/heic';
    }
  }
  return null;
}

export async function sha256Hex(buffer) {
  const digest = await crypto.subtle.digest('SHA-256', buffer);
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

export async function findUpload(db, operationId) {
  const { results } = await db
    .prepare(
      `SELECT operation_id, r2_key, sha256, byte_size, media_type, created_at, updated_at, released_at, release_reason
       FROM attachment_uploads WHERE operation_id = ?1`,
    )
    .bind(operationId)
    .all();
  return results?.[0] ?? null;
}

export async function heldBytes(db) {
  const { results } = await db
    .prepare('SELECT COALESCE(SUM(byte_size), 0) AS total FROM attachment_uploads WHERE released_at IS NULL')
    .all();
  return Number(results?.[0]?.total ?? 0);
}

async function release(db, bucket, row, reason) {
  await bucket.delete(row.r2_key);
  const now = new Date().toISOString();
  await db
    .prepare(
      `UPDATE attachment_uploads SET released_at = ?2, release_reason = ?3
       WHERE operation_id = ?1 AND released_at IS NULL`,
    )
    .bind(row.operation_id, now, reason)
    .run();
}

// Deletes the bytes of photos whose operation Desktop has finished with, and of uploads that never
// got an operation. A failed delete leaves the row unreleased, so the next sweep tries again.
// Returns the number of objects released.
export async function sweepPhotoStaging(env, { now = Date.now() } = {}) {
  const db = env.NOTE_DB;
  const bucket = env.PHOTO_BUCKET;
  if (!bucket) return 0;
  let released = 0;

  const { results: finished } = await db
    .prepare(
      `SELECT u.operation_id, u.r2_key, o.status
       FROM attachment_uploads u JOIN pending_operations o ON o.operation_id = u.operation_id
       WHERE u.released_at IS NULL AND o.status IN ('applied', 'rejected', 'discarded')
       LIMIT 50`,
    )
    .all();
  for (const row of finished ?? []) {
    try {
      await release(db, bucket, row, `ack_${row.status}`);
      released += 1;
    } catch {
      // Retried on the next sweep.
    }
  }

  // Uploads that never got an operation. The row is claimed atomically (no operation, old enough)
  // before its object is deleted, so an operation submitted at the same moment keeps its bytes:
  // POST /api/ops refreshes updated_at before it inserts the operation.
  const orphanCutoff = new Date(now - ORPHAN_AFTER_DAYS * 86400_000).toISOString();
  const { results: orphans } = await db
    .prepare(
      `SELECT u.operation_id, u.r2_key, u.released_at
       FROM attachment_uploads u
       WHERE (u.released_at IS NULL AND u.updated_at < ?1
              AND NOT EXISTS (SELECT 1 FROM pending_operations o WHERE o.operation_id = u.operation_id))
          OR u.release_reason = 'orphan'
       LIMIT 50`,
    )
    .bind(orphanCutoff)
    .all();
  for (const row of orphans ?? []) {
    try {
      if (!row.released_at) {
        const claim = await db
          .prepare(
            `UPDATE attachment_uploads SET released_at = ?2, release_reason = 'orphan'
             WHERE operation_id = ?1 AND released_at IS NULL AND updated_at < ?3
               AND NOT EXISTS (SELECT 1 FROM pending_operations WHERE operation_id = ?1)`,
          )
          .bind(row.operation_id, new Date(now).toISOString(), orphanCutoff)
          .run();
        if (Number(claim.meta?.changes ?? 0) !== 1) continue;
      }
      await bucket.delete(row.r2_key);
      // The row is removed outright, so a later retry of the same operation can upload again.
      await db.prepare("DELETE FROM attachment_uploads WHERE operation_id = ?1 AND release_reason = 'orphan'")
        .bind(row.operation_id).run();
      released += 1;
    } catch {
      // Retried on the next sweep.
    }
  }
  return released;
}

// Called by POST /api/ops before it inserts an attachmentAdd operation. Returns true when an
// unreleased upload with the same bytes exists; it also refreshes updated_at so the orphan sweep
// cannot take the upload while the operation is being inserted.
export async function claimUploadForOperation(db, operationId, sha256, byteSize) {
  const result = await db
    .prepare(
      `UPDATE attachment_uploads SET updated_at = ?4
       WHERE operation_id = ?1 AND sha256 = ?2 AND byte_size = ?3 AND released_at IS NULL`,
    )
    .bind(operationId, sha256, byteSize, new Date().toISOString())
    .run();
  return Number(result.meta?.changes ?? 0) === 1;
}
