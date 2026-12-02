// Phone page: Add Layer (record another growth for chosen samples) and Edit (correct one existing growth).
// Everything comes from SpinLab's published data: data/new_sample_form.json (forms) and data/library.json
// (batches, samples and the Growth projection). The page sends raw text only; SpinLab, the only formal writer,
// validates it again and may ask on the desktop before applying (order, older version, changed samples).

const G = window.GrowthForm;
const state = { forms: [], samples: [], batches: [], growths: [], tails: {}, mode: "add", sending: false, submissionId: null };

function byId(id) {
  return document.getElementById(id);
}

function setStatus(kind, text) {
  const el = byId("submit-status");
  el.className = `submit-status ${kind}`;
  el.textContent = text;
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

function recent() {
  const list = G.remembered();
  byId("recent").hidden = list.length === 0;
  byId("recent-list").innerHTML = list
    .map((e) => `<li>${G.esc(e.kind === "addLayer" ? "Add Layer" : e.kind === "editGrowth" ? "Edit" : "New Sample")} · ${G.esc(e.batch)} — ${G.esc(G.statusOf(e, state.growths))}</li>`)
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
  if (state.sending) return;
  const collected = collect();
  if (collected.error) return setStatus("error", `Not submitted. ${collected.error}`);
  state.sending = true;
  byId("submit-button").disabled = true;
  setStatus("pending", "Submitting…");
  try {
    const response = await fetch("./api/samples", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ submission_id: state.submissionId, fields: collected.fields }),
    });
    if (!response.ok) throw new Error(`Server answered ${response.status}`);
    G.remember({ id: state.submissionId, kind: collected.fields.kind, batch: collected.fields.batch, at: Date.now() });
    state.submissionId = G.makeSubmissionId();
    setStatus("ok", "Submitted. SpinLab will apply it on the desktop; it may ask you to confirm there.");
    recent();
  } catch {
    // Everything typed stays; tapping Submit again resends the same submission (it is never applied twice).
    setStatus("error", "Not submitted. Your entries are still here — tap Submit again when you have signal.");
  } finally {
    state.sending = false;
    byId("submit-button").disabled = false;
  }
}

async function main() {
  els_fields = byId("growth-page-fields");
  state.submissionId = G.makeSubmissionId();
  try {
    const [formResponse, libraryResponse] = await Promise.all([fetch("./data/new_sample_form.json"), fetch("./data/library.json")]);
    if (!formResponse.ok || !libraryResponse.ok) throw new Error("load failed");
    const form = await formResponse.json();
    const library = await libraryResponse.json();
    if (form.growthContract !== 2) throw new Error("not available");
    state.forms = form.growthForms;
    state.samples = (library.samples ?? []).filter((s) => !s.deletedAt);
    state.growths = library.growth?.growths ?? [];
    state.tails = Object.fromEntries((library.growth?.batches ?? []).map((b) => [b.batchId, b.tailGrowthId]));
    state.batches = Array.from(new Set((library.batches ?? []).map((b) => b.id))).sort();
  } catch {
    setStatus("error", "Add Layer / Edit is not available for this Library yet. Reload the page, or publish from SpinLab again.");
    byId("submit-button").disabled = true;
    return;
  }
  render();
  recent();
  const formEl = byId("growth-page-form");
  formEl.addEventListener("change", (event) => {
    const id = event.target?.id;
    if (id === "mode") state.mode = event.target.value;
    if (id === "mode" || id === "batch" || id === "growth" || id === "growthType") {
      // Typed values survive a plain type change only for Add Layer; switching action/batch/growth reloads the form.
      render();
    }
  });
  formEl.addEventListener("submit", submit);
}

main();
