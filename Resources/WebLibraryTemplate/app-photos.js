// Sample Photos on the phone (#263): add photos to the selected Sample. Desktop files them; this page
// only shows what was sent and where each photo stands. Saved photos are not shown here (v1).
(function () {
  const pendingBytes = new Map(); // operation_id -> Uint8Array, only while this page is open
  const sending = new Set(); // operation_id
  let photoOps = [];
  let pickError = "";
  let checkedAbandoned = false;

  const store = () => window.SpinLabMobileStore || null;
  const uploader = () => window.SpinLabPhotoUpload || null;
  const RECEIVED = new Set(["accepted", "held", "applied"]);

  async function refresh() {
    const s = store();
    if (!s) return;
    try {
      const all = await s.listOutbox();
      if (!checkedAbandoned) {
        // A photo whose bytes were lost with an earlier page never reached the cloud: say so plainly.
        checkedAbandoned = true;
        for (const item of all) {
          if (item.kind === uploader()?.KIND && ["local_confirmed", "photo_sending", "photo_waiting_space"].includes(item.status)
              && !pendingBytes.has(item.operation_id)) {
            await s.updateOutboxRecord(item.operation_id, { status: "photo_not_sent", receipt: null });
          }
        }
      }
      photoOps = (await s.listOutbox()).filter((item) => item.kind === uploader()?.KIND);
    } catch {
      photoOps = [];
    }
  }

  function opsFor(lib, sample) {
    return photoOps.filter((item) => item.target_library_id === lib.libraryId && item.target?.sample_uid === sample.sampleUID);
  }

  function renderRow(item) {
    const s = store();
    const label = s ? s.statusLabel(item) : item.status;
    const canRetry = pendingBytes.has(item.operation_id) && !sending.has(item.operation_id)
      && ["photo_sending", "photo_waiting_space", "local_confirmed"].includes(item.status);
    const canDismiss = ["applied", "rejected", "discarded", "photo_not_sent", "conflict"].includes(item.status);
    return `
      <div class="result-outbox-item result-status-${escapeHtml(item.status)}" data-photo-op-id="${escapeHtml(item.operation_id)}">
        <div class="result-outbox-summary">${escapeHtml(item.summary || "Photo")}</div>
        <div class="result-outbox-status">${sending.has(item.operation_id) ? "Sending…" : escapeHtml(label)}</div>
        <div class="result-outbox-actions">
          ${canRetry ? `<button type="button" class="action-button action-button-secondary" data-photo-retry="${escapeHtml(item.operation_id)}">Retry</button>` : ""}
          ${canDismiss ? `<button type="button" class="action-button action-button-secondary" data-photo-dismiss="${escapeHtml(item.operation_id)}">Dismiss</button>` : ""}
        </div>
      </div>`;
  }

  function renderSection(sample) {
    const lib = state.library;
    if (!lib || lib.layoutVersion !== 2 || !lib.libraryId || !sample?.sampleUID || !uploader()) return "";
    const rows = opsFor(lib, sample);
    const unsent = rows.some((item) => pendingBytes.has(item.operation_id) && !RECEIVED.has(item.status));
    return `
      <div class="detail-section photos-section">
        <div class="section-title">Photos</div>
        <div class="photo-add">
          <input type="text" class="result-input" data-photo-caption placeholder="Caption (optional)" aria-label="Photo caption" />
          <label class="action-button photo-pick">
            Add photos
            <input type="file" accept="image/jpeg,image/png,image/heic,image/heif" multiple hidden data-photo-input />
          </label>
        </div>
        ${pickError ? `<div class="result-slot-error">${escapeHtml(pickError)}</div>` : ""}
        ${unsent ? `<div class="result-slot-hint">Keep this page open until each photo says it was received.</div>` : ""}
        ${rows.map(renderRow).join("")}
      </div>`;
  }

  async function sendOne(record) {
    const s = store();
    const bytes = pendingBytes.get(record.operation_id);
    if (!s || !bytes) return;
    sending.add(record.operation_id);
    renderMetadata();
    try {
      const status = await uploader().send(s, record, bytes);
      if (RECEIVED.has(status) || status === "rejected" || status === "conflict") {
        pendingBytes.delete(record.operation_id);
      }
    } finally {
      sending.delete(record.operation_id);
      await refresh();
      renderMetadata();
    }
  }

  async function addFiles(files, caption) {
    const s = store();
    const lib = state.library;
    const sample = selectedSample();
    if (!s || !lib?.libraryId || !sample?.sampleUID) return;
    const errors = [];
    const records = [];
    for (const file of files) {
      const read = await uploader().readPhoto(file);
      if (!read.ok) {
        errors.push(read.error);
        continue;
      }
      const envelope = uploader().makeEnvelope({
        libraryId: lib.libraryId, publishVersion: lib.publishVersion, sampleUID: sample.sampleUID,
        file, sha256: read.sha256, byteSize: read.bytes.length, caption,
      });
      try {
        const record = await s.confirmToOutbox(envelope, null, `${sample.displayName || sample.sampleUID} · ${file.name}`);
        await s.updateOutboxRecord(record.operation_id, { status: "photo_sending" });
        pendingBytes.set(record.operation_id, read.bytes);
        records.push(record);
      } catch (error) {
        errors.push(`${file.name}: ${error?.message || "could not be prepared"}`);
      }
    }
    pickError = errors.join(" ");
    await refresh();
    renderMetadata();
    for (const record of records) await sendOne(record);
  }

  registerFeature({
    renderMetadataPanel(base, sample) {
      return `${base(sample)}${renderSection(sample)}`;
    },

    attachEvents(base) {
      base();
      els.metadataBody.addEventListener("change", (event) => {
        const input = event.target.closest("[data-photo-input]");
        if (!input || !input.files?.length) return;
        const caption = els.metadataBody.querySelector("[data-photo-caption]")?.value || "";
        const files = Array.from(input.files);
        input.value = "";
        void addFiles(files, caption);
      });
      els.metadataBody.addEventListener("click", async (event) => {
        const retry = event.target.closest("[data-photo-retry]");
        if (retry) {
          const record = photoOps.find((item) => item.operation_id === retry.dataset.photoRetry);
          if (record) await sendOne(record);
          return;
        }
        const dismiss = event.target.closest("[data-photo-dismiss]");
        if (dismiss && store()) {
          await store().removeOutboxRecord(dismiss.dataset.photoDismiss);
          await refresh();
          renderMetadata();
        }
      });
      window.addEventListener("beforeunload", (event) => {
        const unsent = photoOps.some((item) => pendingBytes.has(item.operation_id) && !RECEIVED.has(item.status));
        if (unsent) {
          event.preventDefault();
          event.returnValue = "";
        }
      });
      window.addEventListener("online", async () => {
        for (const item of photoOps) {
          if (item.status === "photo_sending" && pendingBytes.has(item.operation_id)) await sendOne(item);
        }
      });
      void refresh().then(() => renderMetadata());
      setInterval(async () => {
        if (photoOps.some((item) => item.status === "accepted" || item.status === "held")) {
          await store()?.pollStatuses?.();
          await refresh();
          renderMetadata();
        }
      }, 10000);
    },
  });
})();
