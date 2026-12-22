// Sample notes section, metadata panel helpers, and export report popover for the SpinLab Web Library.

const THRESHOLD_LABELS = {
  chartBytesWarn: "Chart size warning",
  chartBytesFail: "Chart size failure",
  imageBytesWarn: "Image size warning",
  imageBytesFail: "Image size failure",
  imageCountWarn: "Image count warning",
  imageCountFail: "Image count failure",
};

const THRESHOLD_BYTE_KEYS = new Set(["chartBytesWarn", "chartBytesFail", "imageBytesWarn", "imageBytesFail"]);
const THRESHOLD_COUNT_KEYS = new Set(["imageCountWarn", "imageCountFail"]);

function formatThresholdBytes(bytes) {
  if (!Number.isFinite(bytes)) {
    return String(bytes);
  }
  const units = [
    ["GB", 1024 ** 3],
    ["MB", 1024 ** 2],
    ["KB", 1024],
  ];
  for (const [unit, size] of units) {
    if (bytes >= size) {
      const value = bytes / size;
      const rounded = Number.isInteger(value) ? value : Math.round(value * 10) / 10;
      return `${rounded} ${unit}`;
    }
  }
  return `${bytes} B`;
}

function formatThresholdValue(key, value) {
  if (typeof value !== "number") {
    return String(value ?? "");
  }
  if (THRESHOLD_BYTE_KEYS.has(key)) {
    return formatThresholdBytes(value);
  }
  if (THRESHOLD_COUNT_KEYS.has(key)) {
    return value.toLocaleString();
  }
  return value.toLocaleString();
}

function renderFieldList(entries, emptyMessage) {
  if (!entries.length) {
    return emptyMessage ? `<div class="muted">${escapeHtml(emptyMessage)}</div>` : "";
  }
  return `
    <div class="field-list">
      ${entries
        .map(
          ([label, value]) => `
            <div class="field-row">
              <div class="field-label">${escapeHtml(label)}</div>
              <div class="field-value">${escapeHtml(value)}</div>
            </div>
          `,
        )
        .join("")}
    </div>
  `;
}

function normalizeMetadataKey(key) {
  return String(key ?? "").trim().toLowerCase();
}

function isDuplicateMetadataKey(key) {
  return new Set([
    "编号",
    "sample",
    "batch",
    "substrate",
    "生长温度",
    "温度",
    "氧压",
    "能量",
    "厚度",
  ]).has(normalizeMetadataKey(key));
}

function isEmptyMetadataValue(value) {
  if (value == null) {
    return true;
  }
  if (typeof value === "string") {
    return value.trim().length === 0;
  }
  if (Array.isArray(value)) {
    return value.length === 0;
  }
  if (typeof value === "object") {
    return Object.keys(value).length === 0;
  }
  return false;
}

function clearNoteSavedTimer() {
  if (state.note.savedTimer) {
    window.clearTimeout(state.note.savedTimer);
    state.note.savedTimer = null;
  }
}

function normalizeNoteText(text) {
  return String(text ?? "").replace(/\r\n/g, "\n");
}

function noteStoreApi() {
  return window.SpinLabMobileStore || null;
}

function noteDraftKey(libraryId, sampleUID) {
  return `note:${libraryId || ""}:${sampleUID || ""}`;
}

function currentSampleNotes(sample) {
  if (!sample) return "";
  if (typeof sample.notes === "string") return normalizeNoteText(sample.notes);
  const legacy = sample.metadata?.note;
  return typeof legacy === "string" ? normalizeNoteText(legacy.trim()) : "";
}

function currentSampleNotesHash(sample) {
  if (typeof sample?.notesHash === "string" && /^sha256:[0-9a-f]{64}$/.test(sample.notesHash)) {
    return sample.notesHash;
  }
  return null;
}

const noteDraftCache = new Map(); // key -> { text, baseline, loaded }
let noteOutboxItems = [];
let notePollTimer = null;
let noteRescuePayload = null;

function noteOutboxForSample(libraryId, sampleUID) {
  return noteOutboxItems.filter(
    (item) =>
      item.kind === "noteSet" &&
      item.target_library_id === libraryId &&
      item.target?.sample_uid === sampleUID,
  );
}

function allNoteOutbox() {
  return noteOutboxItems.filter((item) => item.kind === "noteSet");
}

function ensureNotePolling() {
  if (notePollTimer) return;
  notePollTimer = setInterval(() => {
    const hasInFlight = noteOutboxItems.some((item) => item.kind === "noteSet" && noteStoreApi()?.needsPolling?.(item));
    if (!hasInFlight) {
      clearInterval(notePollTimer);
      notePollTimer = null;
      return;
    }
    void refreshNoteOutboxAndPoll({ skipRenderIfEditing: true });
  }, 5000);
}

async function refreshNoteOutboxAndPoll({ skipRenderIfEditing = false } = {}) {
  const store = noteStoreApi();
  if (!store) return;
  try {
    noteOutboxItems = await store.pollStatuses();
  } catch {
    try {
      noteOutboxItems = await store.listOutbox();
    } catch {
      noteOutboxItems = [];
    }
  }
  if (noteOutboxItems.some((item) => item.kind === "noteSet" && store.needsPolling?.(item))) {
    ensureNotePolling();
  }
  if (!(skipRenderIfEditing && state.note.editing)) {
    renderMetadata();
  }
}

function renderNoteOutboxRow(item) {
  const store = noteStoreApi();
  const label = store.statusLabel(item);
  const { retry: canRetry, exportJson: needsRescue, dismiss: canDismiss } = store.rowActions(item);
  return `
    <div class="result-outbox-item result-status-${escapeHtml(item.status)}" data-note-op-id="${escapeHtml(item.operation_id)}">
      <div class="result-outbox-summary">${escapeHtml(item.summary || "Note update")}</div>
      <div class="result-outbox-status">${escapeHtml(label)}</div>
      <div class="result-outbox-actions">
        ${canRetry ? `<button type="button" class="action-button action-button-secondary" data-note-retry="${escapeHtml(item.operation_id)}">Retry</button>` : ""}
        ${needsRescue ? `<button type="button" class="action-button action-button-secondary" data-note-export="${escapeHtml(item.operation_id)}">Export JSON</button>` : ""}
        ${canDismiss ? `<button type="button" class="action-button action-button-secondary" data-note-dismiss="${escapeHtml(item.operation_id)}">Dismiss</button>` : ""}
      </div>
    </div>
  `;
}

function resetNoteState(sampleId, status = "ready") {
  clearNoteSavedTimer();
  state.note.sampleId = sampleId;
  state.note.status = status;
  state.note.error = "";
  state.note.text = "";
  state.note.draft = "";
  state.note.editing = false;
  state.note.requestToken += 1;
  return state.note.requestToken;
}

function renderNoteSection(sample) {
  // A Sample with a note is read note-first on a phone (styles.css).
  const noted = currentSampleNotes(sample).trim() ? " data-noted" : "";
  const lib = state.library;
  const note = state.note;
  const active = note.sampleId === sample.id;
  const displayNotes = active ? note.text : currentSampleNotes(sample);
  const storageReason = noteStoreApi()?.getStorageBlockedReason?.();

  const rescueBanner = noteRescuePayload
    ? `
      <div class="result-error-banner" role="alert">
        <div>Cannot save locally (${escapeHtml(storageReason || "IndexedDB unavailable")}). Export JSON to keep your record.</div>
        <button type="button" class="action-button action-button-secondary" data-note-export-rescue="true">Export JSON</button>
      </div>
    `
    : "";

  const otherNoteOps = lib?.libraryId && sample.sampleUID
    ? allNoteOutbox().filter(
        (item) => !(item.target_library_id === lib.libraryId && item.target?.sample_uid === sample.sampleUID),
      )
    : allNoteOutbox();
  const otherQueueHtml = otherNoteOps.length
    ? `
      <div class="result-other-queue">
        <div class="muted">Other Note updates (${otherNoteOps.length})</div>
        ${otherNoteOps.map(renderNoteOutboxRow).join("")}
      </div>
    `
    : "";

  if (!lib || lib.layoutVersion !== 2 || !sample.sampleUID) {
    return `
      <div class="detail-section note-section"${noted}>
        <div class="detail-section-head">
          <div class="section-title">Note</div>
        </div>
        ${rescueBanner}
        <div class="note-card">
          ${displayNotes.length === 0
            ? `<div class="note-text muted">No note yet.</div>`
            : `<div class="note-text">${escapeHtml(displayNotes)}</div>`}
        </div>
        <div class="muted">Mobile Note editing requires a V2 Library with a stable Sample UID (migration needed).</div>
        ${otherQueueHtml}
      </div>
    `;
  }

  if (!lib.libraryId) {
    return `
      <div class="detail-section note-section"${noted}>
        <div class="detail-section-head">
          <div class="section-title">Note</div>
        </div>
        ${rescueBanner}
        <div class="note-card">
          ${displayNotes.length === 0
            ? `<div class="note-text muted">No note yet.</div>`
            : `<div class="note-text">${escapeHtml(displayNotes)}</div>`}
        </div>
        <div class="muted">Note write-back requires a Library identity (re-publish from SpinLab).</div>
        ${otherQueueHtml}
      </div>
    `;
  }

  const key = noteDraftKey(lib.libraryId, sample.sampleUID);
  const cachedDraft = noteDraftCache.get(key);
  const sampleOps = noteOutboxForSample(lib.libraryId, sample.sampleUID);
  const visibleOps = sampleOps.filter(
    (op) => op.status === "local_confirmed" || op.status === "accepted" || op.status === "held" || op.status === "conflict",
  );
  const opsToShow = visibleOps.length > 0 ? visibleOps : sampleOps.slice(0, 1);
  const hasPending = sampleOps.some(
    (op) => op.status === "local_confirmed" || op.status === "accepted" || op.status === "held",
  );
  const currentHash = currentSampleNotesHash(sample);
  const draftBaselineChanged =
    cachedDraft?.text !== null &&
    cachedDraft?.text !== undefined &&
    cachedDraft?.baseline?.expected_notes_hash &&
    currentHash &&
    cachedDraft.baseline.expected_notes_hash !== currentHash;

  const statusText =
    note.status === "saving"
      ? "Saving..."
      : note.status === "saved"
        ? "Queued for SpinLab"
        : note.status === "error"
          ? note.error
          : "";

  if (note.editing && active) {
    return `
      <div class="detail-section note-section"${noted}>
        <div class="detail-section-head">
          <div class="section-title">Note</div>
          <div class="note-actions">
            <button type="button" class="action-button action-button-secondary" data-note-action="cancel" ${note.status === "saving" ? "disabled" : ""}>Cancel</button>
            <button type="button" class="action-button" data-note-action="save" ${note.status === "saving" ? "disabled" : ""}>Save</button>
          </div>
        </div>
        ${rescueBanner}
        <textarea class="note-editor" data-note-editor="true" spellcheck="true" aria-label="Sample note" ${note.status === "saving" ? "disabled" : ""}>${escapeHtml(note.draft)}</textarea>
        ${draftBaselineChanged ? `<div class="result-slot-hint">Note changed on desktop since draft started; Save submits against your original baseline.</div>` : ""}
        ${hasPending ? `<div class="result-slot-hint">Pending Note update already queued; a new edit is queued separately.</div>` : ""}
        ${statusText ? `<div class="note-status ${note.status === "error" ? "note-error" : ""}">${escapeHtml(statusText)}</div>` : ""}
        ${opsToShow.map(renderNoteOutboxRow).join("")}
        ${otherQueueHtml}
      </div>
    `;
  }

  return `
    <div class="detail-section note-section"${noted}>
      <div class="detail-section-head">
        <div class="section-title">Note</div>
        <div class="note-actions">
          ${sampleOps.length > 0 ? `<button type="button" class="action-button action-button-secondary" data-note-refresh-status="true">Refresh status</button>` : ""}
          <button type="button" class="action-button action-button-secondary" data-note-action="edit" ${note.status === "saving" ? "disabled" : ""}>Edit</button>
        </div>
      </div>
      ${rescueBanner}
      <div class="note-card">
        ${displayNotes.length === 0
          ? `<div class="note-text muted">No note yet.</div>`
          : `<div class="note-text">${escapeHtml(displayNotes)}</div>`}
      </div>
      ${cachedDraft?.text !== null && cachedDraft?.text !== undefined ? `<div class="result-slot-hint">Unsent local draft restored. Click Edit to continue or Save.</div>` : ""}
      ${note.status === "saved" && active ? `<div class="note-status note-ok">Queued for SpinLab</div>` : ""}
      ${note.status === "error" && active ? `<div class="note-status note-error">${escapeHtml(statusText)}</div>` : ""}
      ${opsToShow.map(renderNoteOutboxRow).join("")}
      ${otherQueueHtml}
    </div>
  `;
}

function renderIdentityBlock(sample) {
  return `
    <div class="identity-block">
      <div class="identity-title">${escapeHtml(sample.displayName)}</div>
    </div>
  `;
}

function baseRenderMetadataPanel(sample) {
  const ordered = Array.isArray(sample.orderedMetadata) && sample.orderedMetadata.length
    ? sample.orderedMetadata
    : Object.entries(sample.metadata ?? {}).map(([key, value]) => ({ key, value }));
  const numericEntries = Object.entries(sample.numericDisplay ?? {}).filter(([, value]) => !isEmptyMetadataValue(value));
  const additionalMetadata = ordered.filter(
    (item) => !isDuplicateMetadataKey(item.key) && !isEmptyMetadataValue(item.value),
  );
  return `
    ${renderIdentityBlock(sample)}
    <div class="detail-section">
      <div class="section-title">Numeric tags</div>
      ${renderFieldList(numericEntries, "None")}
    </div>
    ${additionalMetadata.length
      ? `
        <div class="detail-section">
          <div class="section-title">Additional metadata</div>
          ${renderFieldList(additionalMetadata.map((item) => [item.key, item.value ?? ""]))}
        </div>
      `
      : ""}
    ${renderNoteSection(sample)}
  `;
}

function renderMetadataPanel(sample) {
  return runFeatureHook("renderMetadataPanel", baseRenderMetadataPanel, [sample]);
}

function renderReportIssueList(items, listClass, itemClass) {
  return `
    <div class="${listClass}">
      ${items
        .map(
          (item) => `
            <div class="${itemClass}">
              <div><strong>${escapeHtml(item.code)}</strong></div>
              <div class="muted">${escapeHtml(item.message)}</div>
            </div>
          `,
        )
        .join("")}
    </div>
  `;
}

function renderReportStatus(warnings, errors) {
  if (warnings.length === 0 && errors.length === 0) {
    return `
      <div class="report-status-summary report-status-ok">✓ Export completed successfully</div>
      <div class="muted">No warnings or errors.</div>
    `;
  }

  const counts = [
    warnings.length ? `${warnings.length} warning${warnings.length === 1 ? "" : "s"}` : "",
    errors.length ? `${errors.length} error${errors.length === 1 ? "" : "s"}` : "",
  ].filter(Boolean);

  return `
    <div class="report-status-summary report-status-warn">${escapeHtml(counts.join(", "))}</div>
    ${warnings.length ? renderReportIssueList(warnings, "warning-list", "warning") : ""}
    ${errors.length ? renderReportIssueList(errors, "error-list", "error") : ""}
  `;
}

function renderReport() {
  const report = state.report ?? {};
  const warnings = report.warnings ?? [];
  const errors = report.errors ?? [];
  const hasIssues = warnings.length > 0 || errors.length > 0;
  const thresholds = report.thresholds ?? {};

  els.reportBadge.hidden = !hasIssues;
  els.reportStatus.textContent = report.exportedAt ? `Exported ${formatReadableTimestamp(report.exportedAt)}` : "";

  els.reportBody.innerHTML = `
      <div class="report-details-body">
        <div class="detail-section">
          <div class="section-title">Status</div>
          ${renderReportStatus(warnings, errors)}
        </div>
        <div class="report-divider"></div>
        <div class="detail-section report-thresholds">
          <div class="section-title">Thresholds</div>
          ${renderFieldList(
            Object.entries(thresholds).map(([key, value]) => [
              THRESHOLD_LABELS[key] ?? key,
              formatThresholdValue(key, value),
            ]),
          )}
        </div>
      </div>
  `;
}

function setReportPopoverOpen(open) {
  els.reportPopover.hidden = !open;
  els.reportToggle.setAttribute("aria-expanded", String(open));
}

function toggleReportPopover() {
  setReportPopoverOpen(els.reportPopover.hidden);
}

async function loadSelectedSampleNote() {
  const sample = selectedSample();
  if (!sample) {
    resetNoteState(null, "idle");
    renderMetadata();
    return;
  }

  const token = resetNoteState(sample.id, "ready");
  state.note.text = currentSampleNotes(sample);
  state.note.draft = state.note.text;

  const lib = state.library;
  const store = noteStoreApi();
  if (store && lib?.layoutVersion === 2 && lib.libraryId && sample.sampleUID) {
    const key = noteDraftKey(lib.libraryId, sample.sampleUID);
    const before = noteDraftCache.get(key);
    try {
      const saved = await store.loadDraft(key);
      if (token !== state.note.requestToken || state.selectedKey !== sample.id) return;
      if (noteDraftCache.get(key) !== before) {
        // Typed or cancelled while the saved draft was being read: that is newer, keep it.
      } else if (typeof saved?.text === "string") {
        noteDraftCache.set(key, {
          text: saved.text,
          baseline: saved.baseline || null,
          loaded: true,
        });
        state.note.draft = saved.text;
      } else {
        noteDraftCache.set(key, { text: null, baseline: null, loaded: true });
      }
    } catch {
      if (noteDraftCache.get(key) === before) noteDraftCache.set(key, { text: null, baseline: null, loaded: true });
    }
    await refreshNoteOutboxAndPoll();
    return;
  }

  renderMetadata();
}

function enterNoteEditMode() {
  const sample = selectedSample();
  const lib = state.library;
  if (!sample || state.note.sampleId !== sample.id || state.note.status === "saving") {
    return;
  }
  if (!lib || lib.layoutVersion !== 2 || !sample.sampleUID || !lib.libraryId) {
    return;
  }
  clearNoteSavedTimer();
  const key = noteDraftKey(lib.libraryId, sample.sampleUID);
  const cached = noteDraftCache.get(key);
  state.note.editing = true;
  state.note.status = "ready";
  state.note.error = "";
  state.note.draft = typeof cached?.text === "string" ? cached.text : state.note.text;
  renderMetadata();
}

async function handleNoteEditorInput(value) {
  state.note.draft = value;
  const sample = selectedSample();
  const lib = state.library;
  const store = noteStoreApi();
  if (!sample || !lib || lib.layoutVersion !== 2 || !lib.libraryId || !sample.sampleUID || !store) {
    return;
  }
  const key = noteDraftKey(lib.libraryId, sample.sampleUID);
  const existing = noteDraftCache.get(key);
  const baseline = existing?.baseline || {
    publish_version: lib.publishVersion || null,
    expected_notes_hash: currentSampleNotesHash(sample),
    expected_notes: currentSampleNotes(sample),
  };
  noteDraftCache.set(key, { text: value, baseline, loaded: true });
  try {
    await store.saveDraft(key, { text: value, baseline });
    noteRescuePayload = null;
  } catch (error) {
    noteRescuePayload = { kind: "noteDraft", target_library_id: lib.libraryId, sample_uid: sample.sampleUID, note_text: value, baseline };
    state.note.status = "error";
    state.note.error = error?.message || "Could not save locally; export JSON to keep your record.";
    renderMetadata();
  }
}

async function cancelNoteEditMode() {
  const sample = selectedSample();
  const lib = state.library;
  const store = noteStoreApi();
  if (store && lib?.libraryId && sample?.sampleUID) {
    const key = noteDraftKey(lib.libraryId, sample.sampleUID);
    noteDraftCache.set(key, { text: null, baseline: null, loaded: true });
    try {
      await store.deleteDraft(key);
    } catch {
      // Ignore draft clear failure on cancel.
    }
  }
  state.note.editing = false;
  state.note.error = "";
  state.note.draft = state.note.text;
  state.note.status = "ready";
  renderMetadata();
}

async function saveSelectedNote() {
  const sample = selectedSample();
  const lib = state.library;
  const store = noteStoreApi();
  if (!sample || !lib || !store || state.note.sampleId !== sample.id || !state.note.editing || state.note.status === "saving") {
    return;
  }
  if (lib.layoutVersion !== 2 || !sample.sampleUID || !lib.libraryId) {
    return;
  }

  const key = noteDraftKey(lib.libraryId, sample.sampleUID);
  const cached = noteDraftCache.get(key);
  const baselineHash = cached?.baseline?.expected_notes_hash || currentSampleNotesHash(sample);
  const baselinePublishVersion = cached?.baseline?.publish_version ?? (lib.publishVersion || null);
  if (!baselineHash) {
    state.note.status = "error";
    state.note.error = "Missing sample notesHash (re-publish from SpinLab).";
    renderMetadata();
    return;
  }

  const token = ++state.note.requestToken;
  const noteText = normalizeNoteText(state.note.draft ?? "");
  clearNoteSavedTimer();
  state.note.status = "saving";
  state.note.error = "";
  renderMetadata();

  const envelope = {
    operation_id: crypto.randomUUID(),
    kind: "noteSet",
    schema_version: 1,
    target_library_id: lib.libraryId,
    target: {
      sample_uid: sample.sampleUID,
    },
    baseline: {
      publish_version: baselinePublishVersion,
      expected_notes_hash: baselineHash,
    },
    payload: {
      note_text: noteText,
    },
    client_created_at: new Date().toISOString(),
  };
  const preview = noteText.length === 0 ? "(clear)" : noteText.slice(0, 40) + (noteText.length > 40 ? "…" : "");
  const summary = `${sample.displayName || sample.sampleUID} · Note = ${preview}`;

  try {
    const record = await store.confirmToOutbox(envelope, key, summary);
    noteRescuePayload = null;
    noteDraftCache.set(key, { text: null, baseline: null, loaded: true });
    noteOutboxItems = await store.listOutbox();
    if (token !== state.note.requestToken || state.selectedKey !== sample.id) return;

    state.note.text = noteText;
    state.note.draft = noteText;
    state.note.status = "saved";
    state.note.error = "";
    state.note.editing = false;
    renderMetadata();

    try {
      await store.postOperation(record);
    } catch {
      // Offline or transient network failure: record remains safely in IndexedDB outbox.
    }
    noteOutboxItems = await store.listOutbox();
    ensureNotePolling();
    renderMetadata();

    state.note.savedTimer = window.setTimeout(() => {
      if (state.selectedKey === sample.id && state.note.sampleId === sample.id && state.note.status === "saved") {
        state.note.status = "ready";
        renderMetadata();
      }
    }, 1800);
  } catch (error) {
    if (token !== state.note.requestToken || state.selectedKey !== sample.id) return;
    noteRescuePayload = envelope;
    state.note.status = "error";
    state.note.error = error?.message || "Could not save locally; export JSON to keep your record.";
    state.note.editing = true;
    renderMetadata();
  }
}

async function handleNoteOutboxAction(event) {
  const store = noteStoreApi();
  if (!store) return false;

  const retryBtn = event.target.closest("[data-note-retry]");
  if (retryBtn) {
    const opId = retryBtn.dataset.noteRetry;
    const record = noteOutboxItems.find((item) => item.operation_id === opId);
    if (record) {
      try {
        await store.postOperation(record);
      } catch {
        // Keep local_confirmed in outbox.
      }
      await refreshNoteOutboxAndPoll();
    }
    return true;
  }
  const exportBtn = event.target.closest("[data-note-export]");
  if (exportBtn) {
    const opId = exportBtn.dataset.noteExport;
    const record = noteOutboxItems.find((item) => item.operation_id === opId);
    if (record) {
      store.exportJsonBlob(record, `spinlab-note-${opId}.json`);
    }
    return true;
  }
  const dismissBtn = event.target.closest("[data-note-dismiss]");
  if (dismissBtn) {
    await store.removeOutboxRecord(dismissBtn.dataset.noteDismiss);
    await refreshNoteOutboxAndPoll();
    return true;
  }
  const rescueBtn = event.target.closest("[data-note-export-rescue]");
  if (rescueBtn && noteRescuePayload) {
    store.exportJsonBlob(noteRescuePayload, `spinlab-note-rescue-${Date.now()}.json`);
    return true;
  }
  const refreshBtn = event.target.closest("[data-note-refresh-status]");
  if (refreshBtn) {
    await refreshNoteOutboxAndPoll();
    return true;
  }
  return false;
}
