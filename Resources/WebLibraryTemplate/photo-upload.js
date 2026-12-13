// Phone photo sending (#263): checks, upload, then the attachmentAdd operation through the shared outbox.
// The photo bytes are kept only in this page's memory. The outbox record (no bytes) tells the user
// whether the cloud has received the photo; a photo that was not received before the page closed
// shows as "Not sent" and is never reported as received.
(function () {
  const MAX_BYTES = 50 * 1024 * 1024;
  const KIND = "attachmentAdd";

  function detectMediaType(bytes) {
    if (bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return "image/jpeg";
    if (bytes.length >= 8 && bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47) return "image/png";
    if (bytes.length >= 12) {
      const box = String.fromCharCode(bytes[4], bytes[5], bytes[6], bytes[7]);
      const brand = String.fromCharCode(bytes[8], bytes[9], bytes[10], bytes[11]);
      if (box === "ftyp" && ["heic", "heix", "heim", "heis", "hevc", "hevx", "mif1", "msf1"].includes(brand)) return "image/heic";
    }
    return null;
  }

  // Reads one picked file. Returns { ok, bytes, sha256, error }. Never changes the bytes.
  async function readPhoto(file) {
    if (file.size > MAX_BYTES) {
      return { ok: false, error: `${file.name} is larger than 50 MB.` };
    }
    const bytes = new Uint8Array(await file.arrayBuffer());
    if (!detectMediaType(bytes)) {
      return { ok: false, error: `${file.name} is not a JPEG, PNG or HEIC photo.` };
    }
    const sha256 = await window.SpinLabOpCrypto.sha256BytesHex(bytes);
    return { ok: true, bytes, sha256 };
  }

  function makeEnvelope({ libraryId, publishVersion, sampleUID, file, sha256, byteSize, caption }) {
    const payload = { sha256, byte_size: byteSize, original_filename: file.name || "photo" };
    const trimmed = String(caption || "").trim();
    if (trimmed) payload.caption = trimmed;
    if (file.lastModified) payload.taken_at = new Date(file.lastModified).toISOString();
    return {
      operation_id: crypto.randomUUID(),
      kind: KIND,
      schema_version: 1,
      target_library_id: libraryId,
      target: { sample_uid: sampleUID },
      baseline: { publish_version: publishVersion || null },
      payload,
      client_created_at: new Date().toISOString(),
    };
  }

  // Uploads the bytes, then submits the operation. Updates the outbox record at each step and returns
  // the resulting status. Statuses: photo_sending (try again), photo_waiting_space (cloud full, try
  // again later), rejected (the cloud will never take these bytes), accepted / held / applied (received).
  async function send(store, record, bytes, fetchImpl = fetch) {
    const p = record.payload;
    const url = `./api/ops/attachment?operation_id=${encodeURIComponent(record.operation_id)}`
      + `&sha256=${p.sha256}&byte_size=${p.byte_size}`;
    let response;
    try {
      response = await fetchImpl(url, { method: "PUT", body: bytes, headers: { "Content-Type": "application/octet-stream" } });
    } catch {
      await store.updateOutboxRecord(record.operation_id, {
        status: "photo_sending",
        receipt: { message: "No connection. The photo is still on this page; tap Retry." },
      });
      return "photo_sending";
    }
    if (response.status === 507) {
      await store.updateOutboxRecord(record.operation_id, {
        status: "photo_waiting_space",
        receipt: { reason_code: "photo_storage_full", message: "Cloud photo storage is full until SpinLab files earlier photos. Tap Retry later." },
      });
      return "photo_waiting_space";
    }
    if ([400, 409, 413, 415].includes(response.status)) {
      const body = await response.json().catch(() => ({}));
      await store.updateOutboxRecord(record.operation_id, {
        status: "rejected",
        receipt: { reason_code: body.error || `http_${response.status}`, message: rejectionMessage(body.error) },
      });
      return "rejected";
    }
    if (!response.ok) {
      await store.updateOutboxRecord(record.operation_id, {
        status: "photo_sending",
        receipt: { message: `The cloud answered ${response.status}. The photo is still on this page; tap Retry.` },
      });
      return "photo_sending";
    }
    try {
      const posted = await store.postOperation(record);
      if (posted.ok) return posted.status;
      return "conflict";
    } catch {
      await store.updateOutboxRecord(record.operation_id, {
        status: "photo_sending",
        receipt: { message: "Uploaded, but not yet confirmed by the cloud. Tap Retry." },
      });
      return "photo_sending";
    }
  }

  function rejectionMessage(code) {
    switch (code) {
      case "photo_too_large": return "Larger than 50 MB.";
      case "unsupported_photo_type": return "Not a JPEG, PNG or HEIC photo.";
      case "photo_hash_mismatch":
      case "photo_size_mismatch": return "The photo changed while sending. Add it again.";
      case "operation_id_hash_mismatch": return "A different photo was already sent under this id. Add it again.";
      default: return "The cloud refused this photo.";
    }
  }

  window.SpinLabPhotoUpload = { MAX_BYTES, KIND, detectMediaType, readPhoto, makeEnvelope, send };
})();
