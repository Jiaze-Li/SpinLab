// Desktop photo download (Service Auth only, #263).
//   GET /api/desktop/ops/attachment?operation_id=<id>  -> the photo bytes exactly as the phone sent them.
// Desktop checks size and sha256 against the operation before filing, then ACKs; the bytes are
// deleted only after that ACK (see functions/_lib/photos.js).

import { json, requireDesktopServiceAuth } from '../../../_lib/access.js';
import { findUpload } from '../../../_lib/photos.js';

const OPERATION_ID = /^[A-Za-z0-9-]{8,64}$/;

export async function onRequestGet({ request, env }) {
  const authError = await requireDesktopServiceAuth(request, env);
  if (authError) return authError;

  const operationId = new URL(request.url).searchParams.get('operation_id') ?? '';
  if (!OPERATION_ID.test(operationId)) {
    return json({ error: 'operation_id is required.' }, { status: 400 });
  }
  if (!env.PHOTO_BUCKET) {
    return json({ error: 'photo_storage_unavailable' }, { status: 503 });
  }
  const upload = await findUpload(env.NOTE_DB, operationId);
  if (!upload) {
    return json({ error: 'unknown_photo', operation_id: operationId }, { status: 404 });
  }
  if (upload.released_at) {
    return json({ error: 'photo_released', operation_id: operationId, reason: upload.release_reason }, { status: 410 });
  }
  const object = await env.PHOTO_BUCKET.get(upload.r2_key);
  if (!object) {
    return json({ error: 'photo_missing', operation_id: operationId }, { status: 404 });
  }
  return new Response(object.body, {
    headers: {
      'Content-Type': 'application/octet-stream',
      'Content-Length': String(upload.byte_size),
      'X-SpinLab-Sha256': upload.sha256,
      'X-SpinLab-Media-Type': upload.media_type,
      'Cache-Control': 'no-store',
    },
  });
}
