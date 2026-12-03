// Phone page: fill in one new sample and send it to the cloud queue SpinLab collects from.
// Choices (lab, materials, substrate) come from data/new_sample_form.json, exported from the Rules Book.
// The field list (names, units, which are required) is SpinLab's one New Sample definition, copied into
// the same file by the publish script, so this page and the desktop window ask for the same things.
// This page only collects raw numbers; SpinLab converts them and adds units when it receives the sample.
// The unit shown next to a number is a label only.

const M = window.SpinLabMobileStore;
const els = {};
const state = { form: null, submissionId: null, submitted: false, confirmedRecord: null, sending: false, extraSubstrates: 0 };

function draftKey() {
  return `new-sample:${state.form?.libraryId || "default"}`;
}

function setFormLocked(locked) {
  if (!els.fields) return;
  for (const el of els.fields.querySelectorAll("input, select, textarea, button")) {
    el.disabled = locked;
  }
}

function byId(id) {
  return document.getElementById(id);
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

function escapeHtml(value) {
  return String(value)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}

// Fixed when the page opens (and again only for "New another"), so every resend is the same submission.
function makeSubmissionId() {
  if (window.crypto && typeof window.crypto.randomUUID === "function") {
    return window.crypto.randomUUID();
  }
  const bytes = new Uint8Array(16);
  window.crypto.getRandomValues(bytes);
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

function todayString() {
  const now = new Date();
  const month = String(now.getMonth() + 1).padStart(2, "0");
  const day = String(now.getDate()).padStart(2, "0");
  return `${now.getFullYear()}-${month}-${day}`;
}

function selectHtml(id, label, options, { required = false, blankLabel = "Select" } = {}) {
  const optionHtml = options.map((name) => `<option value="${escapeHtml(name)}">${escapeHtml(name)}</option>`).join("");
  return `
    <label class="field">
      <span class="field-label">${escapeHtml(label)}${required ? " *" : ""}</span>
      <select id="${id}"><option value="">${escapeHtml(blankLabel)}</option>${optionHtml}</select>
    </label>`;
}

function numberHtml(field, prefix = "num") {
  const unit = field.unit ? `<span class="field-unit">${escapeHtml(field.unit)}</span>` : "";
  return `
    <label class="field">
      <span class="field-label">${escapeHtml(field.label)}</span>
      <span class="field-input">
        <input id="${prefix}-${field.key}" type="text" inputmode="decimal" placeholder="${escapeHtml(field.placeholder ?? "")}" />
        ${unit}
      </span>
    </label>`;
}

// One substrate row: treatment, material, orientation. Row 0 is the first substrate; each added row
// becomes its own sample in the same batch (same as the desktop window).
function substrateRowHtml(index) {
  const sub = state.form.substrate;
  const defaultName = sub.defaultTreatment;
  const treatments = sub.treatments.filter((name) => name !== defaultName);
  const pick = (kind, label, options, blank, required) => `
    <label class="field substrate-cell">
      <span class="field-label">${escapeHtml(label)}${required ? " *" : ""}</span>
      <select id="sub-${index}-${kind}"><option value="">${escapeHtml(blank)}</option>${options
        .map((name) => `<option value="${escapeHtml(name)}">${escapeHtml(name)}</option>`)
        .join("")}</select>
    </label>`;
  const remove = index === 0
    ? ""
    : `<button type="button" class="substrate-remove" data-remove="${index}" aria-label="Remove this substrate">−</button>`;
  return `
    <div class="substrate-row" data-row="${index}">
      ${pick("treatment", "Treatment", treatments, `Default: ${defaultName}`, false)}
      ${pick("material", "Material", sub.materials, "Select", true)}
      ${pick("orientation", "Orientation", sub.orientations, "Select", true)}
      ${remove}
    </div>`;
}

// "Other" lets a whole batch id be typed when it is not <prefix><number>.
const OTHER_PREFIX = "Other";

function syncBatchInputs() {
  const other = byId("batchPrefix").value === OTHER_PREFIX;
  byId("batchNumber").hidden = other;
  byId("batchFull").hidden = !other;
}

// The batch id: prefix + digits, or the typed full id under "Other". An invalid number is an error, not a guess.
function batchValue() {
  if (byId("batchPrefix").value === OTHER_PREFIX) return { batch: textValue("batchFull") };
  const number = byId("batchNumber").value.trim();
  if (!number) return { batch: "" };
  if (!/^[0-9]+$/.test(number)) return { error: "The batch number must be digits only; choose Other to type a full batch id." };
  return { batch: byId("batchPrefix").value + number };
}

// Dropdown choices (lab, material, batch prefix, substrates) are remembered on this phone, so a run of
// samples like PN120, PN121 only needs the number and the typed values again. Typed fields start empty.
const CHOICES_KEY = "spinlab-new-sample-choices";
const CHOICE_IDS = ["lab", "growthMaterial", "batchPrefix", "growthType"];

function saveChoices() {
  try {
    const rows = Array.from(document.querySelectorAll(".substrate-row")).map((row) => {
      const index = row.dataset.row;
      return {
        treatment: byId(`sub-${index}-treatment`)?.value ?? "",
        material: byId(`sub-${index}-material`)?.value ?? "",
        orientation: byId(`sub-${index}-orientation`)?.value ?? "",
      };
    });
    const choices = { rows };
    CHOICE_IDS.forEach((id) => { choices[id] = byId(id)?.value ?? ""; });
    localStorage.setItem(CHOICES_KEY, JSON.stringify(choices));
  } catch {
    // Storage unavailable: the form still works, it just does not remember.
  }
}

function setSelectIfPresent(id, value) {
  const select = byId(id);
  if (select && value && Array.from(select.options).some((option) => option.value === value)) select.value = value;
}

function restoreChoices() {
  try {
    const choices = JSON.parse(localStorage.getItem(CHOICES_KEY) ?? "null");
    if (!choices) return;
    CHOICE_IDS.forEach((id) => setSelectIfPresent(id, choices[id]));
    (choices.rows ?? []).forEach((row, position) => {
      if (position > 0) addSubstrateRow();
      const index = position === 0 ? 0 : state.extraSubstrates;
      setSelectIfPresent(`sub-${index}-treatment`, row.treatment);
      setSelectIfPresent(`sub-${index}-material`, row.material);
      setSelectIfPresent(`sub-${index}-orientation`, row.orientation);
    });
  } catch {
    // Unreadable saved choices are ignored.
  }
}

// Growth contract (V2 Library): the growth section is the published Growth form, not a PLD field list.
function usesGrowthContract() {
  return state.form && state.form.growthContract === 2 && Array.isArray(state.form.growthForms) && state.form.growthForms.length > 0;
}

function currentGrowthForm() {
  const select = byId("growthType");
  const forms = state.form.growthForms;
  return forms.find((form) => form.growthType === (select ? select.value : "")) ?? forms[0];
}

function renderGrowthFields() {
  window.GrowthForm.render(byId("growth-fields"), currentGrowthForm(), {});
}

function renderGrowthContractForm() {
  const form = state.form;
  state.extraSubstrates = 0;
  els.fields.innerHTML = `
    <div class="field">
      <span class="field-label">Batch *</span>
      <div class="batch-row">
        <select id="batchPrefix" aria-label="Batch prefix">${(form.batchPrefixes ?? [])
          .map((name) => `<option value="${escapeHtml(name)}">${escapeHtml(name)}</option>`)
          .join("")}<option value="${OTHER_PREFIX}">${OTHER_PREFIX}</option></select>
        <input id="batchNumber" type="text" inputmode="numeric" pattern="[0-9]*" placeholder="Number, e.g. 117" aria-label="Batch number" />
        <input id="batchFull" type="text" autocapitalize="characters" placeholder="Full batch id, e.g. 106/SRO1" aria-label="Full batch id" hidden />
      </div>
    </div>
    <fieldset class="field-group">
      <legend>Substrate</legend>
      <div id="substrate-rows">${substrateRowHtml(0)}</div>
      <button type="button" id="add-substrate" class="add-substrate">+ Add substrate</button>
      <p class="field-hint">Each substrate becomes its own sample in this batch.</p>
    </fieldset>
    <fieldset class="field-group">
      <legend>First growth</legend>
      <label class="field">
        <span class="field-label">Growth Type</span>
        <select id="growthType">${form.growthForms
          .map((item) => `<option value="${escapeHtml(item.growthType)}">${escapeHtml(item.label)}</option>`)
          .join("")}</select>
      </label>
      <div id="growth-fields"></div>
    </fieldset>
    <label class="field">
      <span class="field-label">Purpose</span>
      <input id="purpose" type="text" />
    </label>
    <label class="field">
      <span class="field-label">Note</span>
      <input id="note" type="text" />
    </label>`;
  restoreChoices();
  renderGrowthFields();
  syncBatchInputs();
}

function renderForm() {
  if (usesGrowthContract()) return renderGrowthContractForm();
  const form = state.form;
  state.extraSubstrates = 0;
  els.fields.innerHTML = `
    <label class="field">
      <span class="field-label">Date</span>
      <input id="date" type="date" value="${todayString()}" />
    </label>
    ${selectHtml("lab", "Lab", form.labs, { blankLabel: "None" })}
    ${selectHtml("growthMaterial", "Material", form.growthMaterials, { required: true })}
    <div class="field">
      <span class="field-label">Batch *</span>
      <div class="batch-row">
        <select id="batchPrefix" aria-label="Batch prefix">${(form.batchPrefixes ?? [])
          .map((name) => `<option value="${escapeHtml(name)}">${escapeHtml(name)}</option>`)
          .join("")}<option value="${OTHER_PREFIX}">${OTHER_PREFIX}</option></select>
        <input id="batchNumber" type="text" inputmode="numeric" pattern="[0-9]*" placeholder="Number, e.g. 117" aria-label="Batch number" />
        <input id="batchFull" type="text" autocapitalize="characters" placeholder="Full batch id, e.g. 106/SRO1" aria-label="Full batch id" hidden />
      </div>
    </div>
    <fieldset class="field-group">
      <legend>Substrate</legend>
      <div id="substrate-rows">${substrateRowHtml(0)}</div>
      <button type="button" id="add-substrate" class="add-substrate">+ Add substrate</button>
      <p class="field-hint">Each substrate becomes its own sample in this batch.</p>
    </fieldset>
    <fieldset class="field-group">
      <legend>Growth</legend>
      ${form.numberFields.map((field) => numberHtml(field)).join("")}
      <label class="field field-check">
        <input id="hasAttenuator" type="checkbox" />
        <span class="field-label">Attenuator in the beam path</span>
      </label>
    </fieldset>
    <label class="field">
      <span class="field-label">Purpose</span>
      <input id="purpose" type="text" />
    </label>
    <label class="field">
      <span class="field-label">Note</span>
      <input id="note" type="text" />
    </label>
    <details class="field-group">
      <summary>RHEED</summary>
      ${form.rheedFields.map((field) => numberHtml(field, "rheed")).join("")}
    </details>`;
  restoreChoices();
  syncBatchInputs();
}

function addSubstrateRow() {
  state.extraSubstrates += 1;
  const index = state.extraSubstrates;
  byId("substrate-rows").insertAdjacentHTML("beforeend", substrateRowHtml(index));
}

function removeSubstrateRow(index) {
  const row = document.querySelector(`.substrate-row[data-row="${index}"]`);
  if (row) row.remove();
  saveChoices();
}

function substrateAt(index) {
  return {
    treatment: textValue(`sub-${index}-treatment`),
    material: textValue(`sub-${index}-material`),
    orientation: textValue(`sub-${index}-orientation`),
  };
}

function textValue(id) {
  return byId(id).value.trim();
}

// Empty means "not given". Anything else must be a plain number.
function numberValue(id, label) {
  const text = textValue(id);
  if (text === "") {
    return { value: null };
  }
  const value = Number(text);
  if (!Number.isFinite(value)) {
    return { error: `${label} needs a number, for example 250.` };
  }
  return { value };
}

// The Growth-contract submission: raw text only. SpinLab (the only formal writer) normalizes and validates it again.
function collectGrowthContractFields() {
  const batch = batchValue();
  if (batch.error) return { error: batch.error };
  if (!batch.batch) return { error: "Batch required." };
  const first = substrateAt(0);
  if (!first.material || !first.orientation) return { error: "Material, Orientation required." };
  const extras = [];
  for (const row of document.querySelectorAll(".substrate-row")) {
    const index = Number(row.dataset.row);
    if (index === 0) continue;
    const sub = substrateAt(index);
    if (!sub.treatment && !sub.material && !sub.orientation) continue;
    if (!sub.material || !sub.orientation) return { error: "Each added substrate needs a material and an orientation." };
    extras.push(sub);
  }
  const growthForm = currentGrowthForm();
  const read = window.GrowthForm.read(byId("growth-fields"), growthForm);
  if (read.missing.length > 0) return { error: `${read.missing.join(", ")} required.` };
  const fields = {
    kind: "newSample",
    growthContract: 2,
    batch: batch.batch,
    growthType: growthForm.growthType,
    growth: read.growth,
    rulesVersion: growthForm.rulesVersion,
    substrateTreatment: first.treatment,
    substrateMaterial: first.material,
    substrateOrientation: first.orientation,
    purpose: textValue("purpose"),
    note: textValue("note"),
    // The cloud queue still checks these four legacy keys; SpinLab reads the Growth fields above.
    growthMaterial: read.growth.material ?? "-",
  };
  if (extras.length > 0) fields.extraSubstrates = extras;
  return { fields };
}

function collectFields() {
  if (usesGrowthContract()) return collectGrowthContractFields();
  const batch = batchValue();
  if (batch.error) return { error: batch.error };
  const first = substrateAt(0);
  const fields = {
    date: textValue("date"),
    lab: textValue("lab"),
    growthMaterial: textValue("growthMaterial"),
    batch: batch.batch,
    substrateTreatment: first.treatment,
    substrateMaterial: first.material,
    substrateOrientation: first.orientation,
    hasAttenuator: byId("hasAttenuator").checked,
    purpose: textValue("purpose"),
    note: textValue("note"),
    rheed: {},
  };
  const missing = state.form.required.filter((item) => !fields[item.key]).map((item) => item.label);
  if (missing.length > 0) {
    return { error: `${missing.join(", ")} required.` };
  }
  // Added substrates: a blank row is skipped, a half-filled one is an error.
  const extras = [];
  for (const row of document.querySelectorAll(".substrate-row")) {
    const index = Number(row.dataset.row);
    if (index === 0) continue;
    const sub = substrateAt(index);
    if (!sub.treatment && !sub.material && !sub.orientation) continue;
    if (!sub.material || !sub.orientation) {
      return { error: "Each added substrate needs a material and an orientation." };
    }
    extras.push(sub);
  }
  if (extras.length > 0) fields.extraSubstrates = extras;
  for (const field of state.form.numberFields) {
    const result = numberValue(`num-${field.key}`, field.label);
    if (result.error) return { error: result.error };
    if (result.value !== null) fields[field.key] = result.value;
  }
  for (const field of state.form.rheedFields) {
    const result = numberValue(`rheed-${field.key}`, `RHEED ${field.label}`);
    if (result.error) return { error: result.error };
    if (result.value !== null) fields.rheed[field.key] = result.value;
  }
  return { fields };
}

function setStatus(kind, text) {
  els.status.className = `submit-status ${kind}`;
  els.status.textContent = text;
}

function snapshotNewSampleDraft() {
  const formEl = byId("sample-form");
  if (!formEl) return null;
  const inputs = {};
  for (const el of formEl.querySelectorAll("input, select, textarea")) {
    if (!el.id) continue;
    if (el.type === "checkbox") inputs[el.id] = el.checked;
    else inputs[el.id] = el.value;
  }
  return {
    libraryId: state.form?.libraryId || "default",
    publishVersion: state.form?.publishVersion || null,
    extraSubstrates: document.querySelectorAll(".substrate-row").length,
    inputs,
  };
}

function restoreNewSampleDraft(draft) {
  if (!draft || !draft.inputs) return;
  if (draft.libraryId && state.form?.libraryId && draft.libraryId !== state.form.libraryId) {
    showStorageError(`Saved draft belongs to another Library (${draft.libraryId}); not restored here`);
    return;
  }
  const targetRows = Number(draft.extraSubstrates || 1);
  while (document.querySelectorAll(".substrate-row").length < targetRows) {
    addSubstrateRow();
  }
  if (draft.inputs.batchPrefix && byId("batchPrefix")) {
    byId("batchPrefix").value = draft.inputs.batchPrefix;
    syncBatchInputs();
  }
  if (draft.inputs.growthType && byId("growthType")) {
    byId("growthType").value = draft.inputs.growthType;
    renderGrowthFields();
  }
  for (const [id, val] of Object.entries(draft.inputs)) {
    const el = byId(id);
    if (!el) continue;
    if (el.type === "checkbox") el.checked = Boolean(val);
    else el.value = String(val);
  }
}

async function saveNewSampleDraftNow() {
  if (!M || state.confirmedRecord) return;
  const draft = snapshotNewSampleDraft();
  if (!draft) return;
  try {
    await M.saveDraft(draftKey(), draft);
  } catch (err) {
    showStorageError(err?.message || "storage unavailable");
  }
}

async function renderOutbox() {
  const section = byId("outbox-section");
  const listEl = byId("outbox-list");
  if (!section || !listEl || !M) return;
  let items = [];
  try {
    items = await M.pollStatuses();
  } catch {
    return;
  }
  const mine = items.filter((item) => item.kind === "newSample");
  section.hidden = mine.length === 0;
  listEl.innerHTML = mine
    .map((item) => {
      const canRetry = item.status === "local_confirmed";
      const canDismiss = item.status === "applied" || item.status === "discarded" || item.status === "conflict" || item.status === "rejected";
      const retryBtn = canRetry ? ` <button type="button" class="another-button" data-op-retry="${escapeHtml(item.operation_id)}">Retry</button>` : "";
      const exportBtn = ` <button type="button" class="another-button" data-op-export="${escapeHtml(item.operation_id)}">Export JSON</button>`;
      const dismissBtn = canDismiss ? ` <button type="button" class="another-button" data-op-dismiss="${escapeHtml(item.operation_id)}">Clear</button>` : "";
      return `<li><strong>${escapeHtml(item.summary || item.kind)}</strong> — ${escapeHtml(M.statusLabel(item))}${retryBtn}${exportBtn}${dismissBtn}</li>`;
    })
    .join("");
}

async function submit(event) {
  event.preventDefault();
  if (state.sending) return;

  // If already confirmed locally, never mint a new operation_id; retry uploading the exact confirmed record.
  if (state.confirmedRecord) {
    state.sending = true;
    els.submit.disabled = true;
    setStatus("pending", "Retrying upload…");
    try {
      const result = await M.postOperation(state.confirmedRecord);
      state.submitted = true;
      if (result.conflict) {
        setStatus("error", "Conflict: this operation ID already exists with different content. Export JSON or start a new entry.");
      } else {
        setStatus("ok", "Received by cloud. SpinLab will collect it shortly.");
      }
    } catch {
      setStatus("pending", "Saved on phone (not uploaded yet). Tap Retry when online or Export JSON.");
      els.submit.disabled = false;
    } finally {
      state.sending = false;
      await renderOutbox();
    }
    return;
  }

  const collected = collectFields();
  if (collected.error) {
    setStatus("error", `Not submitted. ${collected.error}`);
    return;
  }
  state.sending = true;
  els.submit.disabled = true;
  setStatus("pending", "Saving on phone…");

  const libraryId = state.form?.libraryId || "default";
  const publishVersion = state.form?.publishVersion || null;
  const envelope = {
    operation_id: state.submissionId,
    kind: "newSample",
    schema_version: 1,
    target_library_id: libraryId,
    target: { batch_id: collected.fields.batch },
    baseline: publishVersion ? { publish_version: publishVersion } : {},
    payload: collected.fields,
    client_created_at: new Date().toISOString(),
  };

  let record;
  try {
    record = await M.confirmToOutbox(envelope, draftKey(), `New Sample · ${collected.fields.batch}`);
    state.confirmedRecord = record;
    state.submitted = true;
    setFormLocked(true);
  } catch (err) {
    showStorageError(err?.message || "IndexedDB failed");
    setStatus("error", "Cannot save locally on this device. Tap Export JSON to keep your record.");
    state.sending = false;
    els.submit.disabled = false;
    return;
  }

  els.another.hidden = false;
  setStatus("pending", "Saved on phone. Uploading…");
  try {
    const result = await M.postOperation(record);
    if (result.conflict) {
      setStatus("error", "Conflict: this operation ID already exists with different content. Export JSON or start a new entry.");
    } else {
      setStatus("ok", "Received by cloud. SpinLab will collect it shortly.");
    }
  } catch {
    setStatus("pending", "Saved on phone (not uploaded yet). Tap Retry when online or Export JSON.");
    els.submit.disabled = false;
  } finally {
    state.sending = false;
    await renderOutbox();
  }
}

function startAnother() {
  state.submissionId = makeSubmissionId();
  state.submitted = false;
  state.confirmedRecord = null;
  setFormLocked(false);
  els.submit.disabled = false;
  els.another.hidden = true;
  setStatus("", "");
  renderForm();
  void M?.deleteDraft(draftKey()).catch(() => {});
}

// "Synced MM-DD HH:mm": when SpinLab last published anything (samples, charts or rules) to this site.
async function showSyncInfo() {
  const box = byId("sync-info");
  try {
    const response = await fetch("./data/export_report.json", { cache: "no-store" });
    if (!response.ok) return;
    const when = new Date((await response.json()).exportedAt);
    if (!box || Number.isNaN(when.getTime())) return;
    const pad = (n) => String(n).padStart(2, "0");
    box.textContent = `Synced ${pad(when.getMonth() + 1)}-${pad(when.getDate())} ${pad(when.getHours())}:${pad(when.getMinutes())}`;
    box.hidden = false;
  } catch {
    // No sync line when the report cannot be read.
  }
}

async function main() {
  els.fields = byId("form-fields");
  els.status = byId("submit-status");
  els.submit = byId("submit-button");
  els.another = byId("another-button");
  state.submissionId = makeSubmissionId();
  if (M) {
    M.registerServiceWorker();
    void M.requestPersistence();
  }
  try {
    const response = await fetch("./data/new_sample_form.json");
    if (!response.ok) throw new Error(`Failed to load form options (${response.status})`);
    state.form = await response.json();
  } catch (error) {
    setStatus("error", "Could not load the form options. Reload the page.");
    els.submit.disabled = true;
    await renderOutbox();
    return;
  }
  void showSyncInfo();
  renderForm();
  if (usesGrowthContract()) byId("growth-link").hidden = false;
  if (M) {
    try {
      const savedDraft = await M.loadDraft(draftKey());
      restoreNewSampleDraft(savedDraft);
    } catch (err) {
      showStorageError(err?.message || "storage unavailable");
    }
  }
  await renderOutbox();
  byId("sample-form").addEventListener("input", () => void saveNewSampleDraftNow());
  byId("sample-form").addEventListener("change", (event) => {
    if (event.target && event.target.id === "batchPrefix") syncBatchInputs();
    if (event.target && event.target.id === "growthType") renderGrowthFields();
    if (event.target instanceof HTMLSelectElement) saveChoices();
    void saveNewSampleDraftNow();
  });
  byId("sample-form").addEventListener("submit", submit);
  byId("sample-form").addEventListener("click", (event) => {
    const target = event.target;
    if (!(target instanceof HTMLElement)) return;
    if (target.id === "add-substrate") { addSubstrateRow(); saveChoices(); void saveNewSampleDraftNow(); }
    if (target.dataset.remove) { removeSubstrateRow(Number(target.dataset.remove)); void saveNewSampleDraftNow(); }
  });
  byId("export-draft-button")?.addEventListener("click", () => {
    const collected = collectFields();
    M?.exportJsonBlob(collected.fields || snapshotNewSampleDraft(), `spinlab-new-sample-backup-${Date.now()}.json`);
  });
  byId("outbox-list")?.addEventListener("click", async (event) => {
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
        await renderOutbox();
      }
    } else if (exportId) {
      const item = list.find((o) => o.operation_id === exportId);
      if (item) M.exportJsonBlob(item, `spinlab-op-${exportId}.json`);
    } else if (dismissId) {
      await M.removeOutboxRecord(dismissId);
      await renderOutbox();
    }
  });
  els.another.addEventListener("click", startAnother);
  window.addEventListener("online", () => void renderOutbox());
}

main();
