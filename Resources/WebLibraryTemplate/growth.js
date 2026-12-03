// Phone page: Add Layer (record another growth for chosen samples) and Edit (correct one existing growth).
// Everything comes from SpinLab's published data: data/new_sample_form.json (forms) and data/library.json
// (batches, samples and the Growth projection). The page sends raw text only; SpinLab, the only formal writer,
// validates it again and may ask on the desktop before applying (order, older version, changed samples).

const G = window.GrowthForm;
const M = window.SpinLabMobileStore;
const state = {
  forms: [],
  samples: [],
  batches: [],
  growths: [],
  tails: {},
  libraryId: "default",
  publishVersion: null,
  draftBaseline: null,
  confirmedRecord: null,
  restoringDraft: false,
  restoreEpoch: 0,
  mode: "add",
  sending: false,
  submissionId: null,
};

function draftKeyFor(mode, batch, growthId) {
  return `growth:${state.libraryId}:${mode || state.mode}:${batch || ""}:${mode === "edit" ? (growthId || "none") : "new"}`;
}

function currentDraftKey() {
  const batch = byId("batch")?.value ?? state.batches[0] ?? "";
  const growthId = byId("growth")?.value ?? "";
  return draftKeyFor(state.mode, batch, growthId);
}

function setFormLocked(locked) {
  if (!els_fields) return;
  for (const el of els_fields.querySelectorAll("input, select, textarea, button")) {
    el.disabled = locked;
  }
}

function byId(id) {
  return document.getElementById(id);
}

function setStatus(kind, text) {
  const el = byId("submit-status");
  el.className = `submit-status ${kind}`;
  el.textContent = text;
}

function showStorageError(message) {
  const banner = byId("storage-error");
  if (banner) {
    banner.textContent = `Cannot save locally on this device (${message}). Use Export JSON to keep your record.`;
    banner.hidden = false;
  }
  const exportBtn = byId("export-draft-button");
  if (exportBtn) exportBtn.hidden = false;
}

function batchSamples(batch) {
  return state.samples.filter((s) => s.batchId === batch);
}

function uidOf(sample) {
  return sample.sampleUID || sample.id;
}

function batchGrowths(batch) {
  return state.growths.filter((g) => g.batchId === batch).sort((a, b) => a.order - b.order);
}

function currentForm() {
  const select = byId("growthType");
  return state.forms.find((f) => f.growthType === (select ? select.value : "")) ?? state.forms[0];
}

function render() {
  const batch = byId("batch")?.value ?? state.batches[0] ?? "";
  const growths = batchGrowths(batch);
  const growthId = byId("growth")?.value ?? "";
  const editing = state.mode === "edit";
  const target = editing ? growths.find((g) => g.id === growthId) ?? growths[0] : null;
  const participants = new Map((target?.participants ?? []).map((p) => [p.uid, p.state]));
  const live = batchSamples(batch);
  const rows = live.map((s) => {
    const uid = uidOf(s);
    const checked = editing ? participants.has(uid) : false;
    return `<label class="field field-check"><input type="checkbox" class="pick" value="${G.esc(uid)}"${checked ? " checked" : ""} />
      <span class="field-label">${G.esc(s.displayName ?? uid)}</span></label>`;
  });
  // Participants of an edited growth that are in Trash or deleted are kept as they are and not selectable.
  const locked = editing
    ? (target?.participants ?? []).filter((p) => !live.some((s) => uidOf(s) === p.uid))
        .map((p) => `<p class="field-hint">${p.state === "deleted" ? "Deleted sample" : "Sample in Trash"} (kept)</p>`)
    : [];
  els_fields.innerHTML = `
    <label class="field"><span class="field-label">Action</span>
      <select id="mode"><option value="add"${editing ? "" : " selected"}>Add Layer</option><option value="edit"${editing ? " selected" : ""}>Edit a growth</option></select></label>
    <label class="field"><span class="field-label">Batch *</span>
      <select id="batch">${state.batches.map((b) => `<option value="${G.esc(b)}"${b === batch ? " selected" : ""}>${G.esc(b)}</option>`).join("")}</select></label>
    ${editing ? `<label class="field"><span class="field-label">Growth *</span>
      <select id="growth">${growths.map((g, i) => `<option value="${G.esc(g.id)}"${target && g.id === target.id ? " selected" : ""}>Growth ${i + 1} · ${G.esc(g.typeLabel)} · ${G.esc(g.occurredOn ?? "Date unknown")}</option>`).join("")}</select></label>` : ""}
    <fieldset class="field-group"><legend>Samples *</legend>${rows.join("")}${locked.join("")}
      <p class="field-hint">${editing ? "Changing the samples changes which samples took part in this growth; SpinLab will ask on the desktop to confirm." : "Parameters are recorded once and apply to every selected sample."}</p></fieldset>
    <fieldset class="field-group"><legend>Growth</legend>
      <label class="field"><span class="field-label">Growth Type</span>
        <select id="growthType">${state.forms.map((f) => `<option value="${G.esc(f.growthType)}"${target && f.growthType === target.typeId ? " selected" : ""}>${G.esc(f.label)}</option>`).join("")}</select></label>
      <div id="growth-values"></div></fieldset>`;
  const values = {};
  if (target) {
    if (target.occurredOn) values.growthDate = target.occurredOn;
    for (const p of target.parameters) values[p.tag] = G.text(p.value);
  }
  G.render(byId("growth-values"), currentForm(), editing ? values : {});
}

let els_fields;

async function recent() {
  let outbox = [];
  if (M) {
    try {
      outbox = await M.pollStatuses();
    } catch {
      // Handled via storage error banner if needed.
    }
  }
  const legacy = G.remembered().filter((e) => !outbox.some((o) => o.operation_id === e.id));
  byId("recent").hidden = outbox.length === 0 && legacy.length === 0;
  const outboxHtml = outbox.map((item) => {
    const canRetry = item.status === "local_confirmed";
    const canDismiss = item.status === "applied" || item.status === "discarded" || item.status === "conflict" || item.status === "rejected";
    const retryBtn = canRetry ? ` <button type="button" class="another-button" data-op-retry="${G.esc(item.operation_id)}">Retry</button>` : "";
    const exportBtn = ` <button type="button" class="another-button" data-op-export="${G.esc(item.operation_id)}">Export JSON</button>`;
    const dismissBtn = canDismiss ? ` <button type="button" class="another-button" data-op-dismiss="${G.esc(item.operation_id)}">Clear</button>` : "";
    return `<li><strong>${G.esc(item.summary || item.kind)}</strong> — ${G.esc(M.statusLabel(item))}${retryBtn}${exportBtn}${dismissBtn}</li>`;
  });
  const legacyHtml = legacy.map(
    (e) => `<li>${G.esc(e.kind === "addLayer" ? "Add Layer" : e.kind === "editGrowth" ? "Edit" : "New Sample")} · ${G.esc(e.batch)} — ${G.esc(G.statusOf(e, state.growths))}</li>`,
  );
  byId("recent-list").innerHTML = outboxHtml.concat(legacyHtml).join("");
}

function captureCurrentBaseline() {
  const batch = byId("batch")?.value ?? state.batches[0] ?? "";
  const growthId = byId("growth")?.value ?? "";
  const form = currentForm();
  const target = state.mode === "edit" ? batchGrowths(batch).find((g) => g.id === growthId) ?? batchGrowths(batch)[0] : null;
  return {
    libraryId: state.libraryId,
    publishVersion: state.publishVersion,
    rulesVersion: form?.rulesVersion ?? null,
    observedTail: state.mode === "add" ? (state.tails[batch] ?? null) : null,
    basedOnFingerprint: state.mode === "edit" ? (target?.fingerprint ?? null) : null,
  };
}

function snapshotDraft() {
  const formEl = byId("growth-page-form");
  if (!formEl) return null;
  const growthValues = {};
  for (const el of formEl.querySelectorAll("#growth-values input, #growth-values select")) {
    if (el.id) growthValues[el.id] = el.value;
  }
  const baseline = state.draftBaseline || captureCurrentBaseline();
  return {
    mode: state.mode,
    batch: byId("batch")?.value ?? "",
    growth: byId("growth")?.value ?? "",
    growthType: byId("growthType")?.value ?? "",
    picked: Array.from(formEl.querySelectorAll(".pick:checked")).map((el) => el.value),
    growthValues,
    libraryId: baseline.libraryId,
    publishVersion: baseline.publishVersion,
    rulesVersion: baseline.rulesVersion,
    observedTail: baseline.observedTail,
    basedOnFingerprint: baseline.basedOnFingerprint,
  };
}

function restoreDraft(draft) {
  if (!draft) return;
  if (draft.libraryId && state.libraryId && draft.libraryId !== state.libraryId) {
    showStorageError(`Saved draft belongs to another Library (${draft.libraryId}); not restored here`);
    return;
  }
  if (draft.mode === "add" || draft.mode === "edit") state.mode = draft.mode;
  render();
  if (draft.batch && byId("batch")) byId("batch").value = draft.batch;
  render();
  if (draft.growth && byId("growth")) byId("growth").value = draft.growth;
  if (draft.growthType && byId("growthType")) byId("growthType").value = draft.growthType;
  render();
  if (Array.isArray(draft.picked)) {
    const set = new Set(draft.picked);
    for (const el of document.querySelectorAll(".pick")) {
      el.checked = set.has(el.value);
    }
  }
  if (draft.growthValues && typeof draft.growthValues === "object") {
    for (const [id, val] of Object.entries(draft.growthValues)) {
      const el = byId(id);
      if (el) el.value = val;
    }
  }
  state.draftBaseline = {
    libraryId: draft.libraryId || state.libraryId,
    publishVersion: draft.publishVersion ?? null,
    rulesVersion: draft.rulesVersion ?? null,
    observedTail: draft.observedTail ?? null,
    basedOnFingerprint: draft.basedOnFingerprint ?? null,
  };
  if (state.draftBaseline.publishVersion && state.publishVersion && state.draftBaseline.publishVersion !== state.publishVersion) {
    setStatus("pending", "Restored draft from an earlier publish; original baseline is preserved.");
  }
}

async function saveDraftNow() {
  if (!M || state.confirmedRecord || state.restoringDraft) return;
  const draft = snapshotDraft();
  if (!draft) return;
  try {
    await M.saveDraft(currentDraftKey(), draft);
    await renderDraftsList();
  } catch (err) {
    showStorageError(err?.message || "storage unavailable");
  }
}

async function restoreDraftForCurrentTarget() {
  if (!M) return;
  const epoch = ++state.restoreEpoch;
  state.restoringDraft = true;
  const submitBtn = byId("submit-button");
  if (submitBtn) submitBtn.disabled = true;
  try {
    const existing = await M.loadDraft(currentDraftKey());
    if (epoch !== state.restoreEpoch) return;
    if (existing) {
      restoreDraft(existing);
    } else {
      state.draftBaseline = captureCurrentBaseline();
    }
  } catch (err) {
    showStorageError(err?.message || "storage unavailable");
  } finally {
    if (epoch === state.restoreEpoch) {
      state.restoringDraft = false;
      if (submitBtn) submitBtn.disabled = Boolean(state.confirmedRecord);
    }
  }
}

async function renderDraftsList() {
  const section = byId("drafts-section");
  const listEl = byId("drafts-list");
  if (!section || !listEl || !M) return;
  let drafts = [];
  try {
    drafts = (await M.listDrafts()).filter((d) => d.pageKey.startsWith("growth:"));
  } catch {
    return;
  }
  section.hidden = drafts.length === 0;
  listEl.innerHTML = drafts
    .map((entry) => {
      const d = entry.data || {};
      const sameLib = !d.libraryId || d.libraryId === state.libraryId;
      const modeLabel = d.mode === "edit" ? "Edit" : "Add Layer";
      const targetLabel = `${modeLabel} · ${d.batch || "-"}${d.mode === "edit" && d.growth ? ` · ${d.growth}` : ""}`;
      const libHint = sameLib ? "" : ` (Library ${d.libraryId})`;
      const restoreBtn = sameLib ? ` <button type="button" class="another-button" data-draft-restore="${G.esc(entry.pageKey)}">Restore</button>` : "";
      const exportBtn = ` <button type="button" class="another-button" data-draft-export="${G.esc(entry.pageKey)}">Export JSON</button>`;
      const discardBtn = ` <button type="button" class="another-button" data-draft-discard="${G.esc(entry.pageKey)}">Discard</button>`;
      return `<li><strong>${G.esc(targetLabel)}</strong>${G.esc(libHint)}${restoreBtn}${exportBtn}${discardBtn}</li>`;
    })
    .join("");
}

function collect() {
  const batch = byId("batch").value;
  const form = currentForm();
  const read = G.read(byId("growth-values"), form);
  const picked = Array.from(document.querySelectorAll(".pick:checked")).map((el) => el.value);
  const editing = state.mode === "edit";
  const growth = editing ? batchGrowths(batch).find((g) => g.id === byId("growth").value) : null;
  if (editing && !growth) return { error: "This batch has no growth to edit." };
  // Participants kept as they are (Trash/deleted) stay in the list of an edit.
  const kept = growth ? growth.participants.filter((p) => !batchSamples(batch).some((s) => uidOf(s) === p.uid)).map((p) => p.uid) : [];
  const uids = editing ? growth.participants.map((p) => p.uid).filter((u) => picked.includes(u) || kept.includes(u)).concat(picked.filter((u) => !growth.participants.some((p) => p.uid === u))) : picked;
  if (picked.length === 0) return { error: "Select at least one sample." };
  if (read.missing.length > 0 && !editing) return { error: `${read.missing.join(", ")} required.` };
  const fields = {
    kind: editing ? "editGrowth" : "addLayer",
    growthContract: 2,
    batch,
    growthType: form.growthType,
    growth: read.growth,
    rulesVersion: form.rulesVersion,
    sampleUIDs: uids,
    // The cloud queue still checks these legacy keys; SpinLab reads the fields above for this kind.
    growthMaterial: read.growth.material ?? "-",
    substrateMaterial: "-",
    substrateOrientation: "-",
  };
  if (editing) {
    fields.growthId = growth.id;
    fields.basedOnFingerprint = growth.fingerprint;
  } else {
    fields.observedTail = state.tails[batch] ?? null;
  }
  return { fields };
}

async function submit(event) {
  event.preventDefault();
  if (state.sending || state.restoringDraft) return;

  // If already confirmed locally, never mint a new operation_id; retry uploading the exact confirmed record.
  if (state.confirmedRecord) {
    state.sending = true;
    byId("submit-button").disabled = true;
    setStatus("pending", "Retrying upload…");
    try {
      const result = await M.postOperation(state.confirmedRecord);
      if (result.conflict) {
        setStatus("error", "Conflict: this operation ID already exists with different content. Export JSON or start a new entry.");
      } else {
        setStatus("ok", "Received by cloud. SpinLab will apply it on the desktop.");
      }
    } catch {
      setStatus("pending", "Saved on phone (not uploaded yet). Tap Retry when online or Export JSON.");
      byId("submit-button").disabled = false;
    } finally {
      state.sending = false;
      await recent();
    }
    return;
  }

  const collected = collect();
  if (collected.error) return setStatus("error", `Not submitted. ${collected.error}`);
  state.sending = true;
  byId("submit-button").disabled = true;
  setStatus("pending", "Saving on phone…");

  const f = collected.fields;
  const baseline = state.draftBaseline || captureCurrentBaseline();
  if (f.kind === "addLayer") {
    f.observedTail = baseline.observedTail ?? null;
  } else if (f.kind === "editGrowth") {
    f.basedOnFingerprint = baseline.basedOnFingerprint ?? f.basedOnFingerprint;
  }
  if (baseline.rulesVersion) {
    f.rulesVersion = baseline.rulesVersion;
  }

  const envelope = {
    operation_id: state.submissionId,
    kind: f.kind,
    schema_version: 1,
    target_library_id: baseline.libraryId || state.libraryId,
    target: {
      batch_id: f.batch,
      ...(f.growthId ? { growth_id: f.growthId } : {}),
    },
    baseline: {
      ...(baseline.publishVersion ? { publish_version: baseline.publishVersion } : {}),
      ...(f.kind === "addLayer" ? { observed_tail: baseline.observedTail ?? null } : {}),
      ...(f.kind === "editGrowth" ? { based_on_fingerprint: baseline.basedOnFingerprint ?? null } : {}),
    },
    payload: f,
    client_created_at: new Date().toISOString(),
  };

  let record;
  try {
    const label = `${f.kind === "editGrowth" ? "Edit" : "Add Layer"} · ${f.batch}`;
    record = await M.confirmToOutbox(envelope, currentDraftKey(), label);
    state.confirmedRecord = record;
    state.draftBaseline = null;
    setFormLocked(true);
  } catch (err) {
    showStorageError(err?.message || "IndexedDB failed");
    setStatus("error", "Cannot save locally on this device. Tap Export JSON to keep your record.");
    state.sending = false;
    byId("submit-button").disabled = false;
    return;
  }

  const anotherBtn = byId("another-button");
  if (anotherBtn) anotherBtn.hidden = false;

  setStatus("pending", "Saved on phone. Uploading…");
  try {
    const result = await M.postOperation(record);
    if (result.conflict) {
      setStatus("error", "Conflict: this operation ID already exists with different content. Export JSON or start a new entry.");
    } else {
      setStatus("ok", "Received by cloud. SpinLab will apply it on the desktop.");
    }
  } catch {
    setStatus("pending", "Saved on phone (not uploaded yet). Tap Retry when online or Export JSON.");
    byId("submit-button").disabled = false;
  } finally {
    state.sending = false;
    await recent();
  }
}

function startAnotherGrowth() {
  const key = currentDraftKey();
  state.confirmedRecord = null;
  state.draftBaseline = null;
  state.submissionId = G.makeSubmissionId();
  setFormLocked(false);
  byId("submit-button").disabled = false;
  const anotherBtn = byId("another-button");
  if (anotherBtn) anotherBtn.hidden = true;
  setStatus("", "");
  render();
  void M?.deleteDraft(key).then(() => renderDraftsList()).catch(() => {});
}

async function main() {
  els_fields = byId("growth-page-fields");
  state.submissionId = G.makeSubmissionId();
  if (M) {
    M.registerServiceWorker();
    void M.requestPersistence();
  }
  try {
    const [formResponse, libraryResponse] = await Promise.all([fetch("./data/new_sample_form.json"), fetch("./data/library.json")]);
    if (!formResponse.ok || !libraryResponse.ok) throw new Error("load failed");
    const form = await formResponse.json();
    const library = await libraryResponse.json();
    if (form.growthContract !== 2) throw new Error("not available");
    state.forms = form.growthForms;
    state.libraryId = library.libraryId || form.libraryId || "default";
    state.publishVersion = library.publishVersion || form.publishVersion || null;
    state.samples = (library.samples ?? []).filter((s) => !s.deletedAt);
    state.growths = library.growth?.growths ?? [];
    state.tails = Object.fromEntries((library.growth?.batches ?? []).map((b) => [b.batchId, b.tailGrowthId]));
    state.batches = Array.from(new Set((library.batches ?? []).map((b) => b.id))).sort();
  } catch {
    setStatus("error", "Add Layer / Edit is not available for this Library yet. Reload the page, or publish from SpinLab again.");
    byId("submit-button").disabled = true;
    await recent();
    return;
  }
  render();
  if (M) {
    try {
      const allDrafts = await M.listDrafts();
      const prefix = `growth:${state.libraryId}:`;
      const matching = allDrafts.find((d) => d.pageKey.startsWith(prefix));
      if (matching?.data) {
        restoreDraft(matching.data);
      }
      await renderDraftsList();
    } catch (err) {
      showStorageError(err?.message || "storage unavailable");
    }
  }
  await recent();
  const formEl = byId("growth-page-form");
  formEl.addEventListener("input", (event) => {
    const id = event.target?.id;
    // Target selectors fire `input` before `change` while the form still holds the previous target's values.
    if (id === "mode" || id === "batch" || id === "growth") return;
    if (!state.restoringDraft && !state.draftBaseline) state.draftBaseline = captureCurrentBaseline();
    void saveDraftNow();
  });
  formEl.addEventListener("change", (event) => {
    const id = event.target?.id;
    if (id === "mode") state.mode = event.target.value;
    if (id === "mode" || id === "batch" || id === "growth") {
      state.draftBaseline = null;
      render();
      void restoreDraftForCurrentTarget();
      return;
    } else if (id === "growthType") {
      render();
    }
    void saveDraftNow();
  });
  byId("drafts-list")?.addEventListener("click", async (event) => {
    const target = event.target;
    if (!(target instanceof HTMLElement) || !M) return;
    const restoreKey = target.dataset.draftRestore;
    const exportKey = target.dataset.draftExport;
    const discardKey = target.dataset.draftDiscard;
    if (restoreKey) {
      const draft = await M.loadDraft(restoreKey);
      if (draft) restoreDraft(draft);
    } else if (exportKey) {
      const draft = await M.loadDraft(exportKey);
      if (draft) M.exportJsonBlob(draft, `spinlab-draft-${Date.now()}.json`);
    } else if (discardKey) {
      await M.deleteDraft(discardKey);
      await renderDraftsList();
    }
  });
  formEl.addEventListener("submit", submit);
  byId("another-button")?.addEventListener("click", startAnotherGrowth);
  byId("export-draft-button")?.addEventListener("click", () => {
    const collected = collect();
    M?.exportJsonBlob(collected.fields || snapshotDraft(), `spinlab-growth-backup-${Date.now()}.json`);
  });
  byId("recent-list")?.addEventListener("click", async (event) => {
    const target = event.target;
    if (!(target instanceof HTMLElement) || !M) return;
    const retryId = target.dataset.opRetry;
    const exportId = target.dataset.opExport;
    const dismissId = target.dataset.opDismiss;
    const list = await M.listOutbox();
    if (retryId) {
      const item = list.find((o) => o.operation_id === retryId);
      if (item) {
        try { await M.postOperation(item); } catch {}
        await recent();
      }
    } else if (exportId) {
      const item = list.find((o) => o.operation_id === exportId);
      if (item) M.exportJsonBlob(item, `spinlab-op-${exportId}.json`);
    } else if (dismissId) {
      await M.removeOutboxRecord(dismissId);
      await recent();
    }
  });
  window.addEventListener("online", () => void recent());
}

main();
