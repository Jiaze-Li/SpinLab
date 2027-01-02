// Research topic pages: what SpinLab calculated stands apart from what an AI wrote. This file writes both marks, so no text of
// an update can. "SpinLab Computed" is only for `toolResults` of an update (ResearchToolResult.swift): results of an analysis
// tool that SpinLab calculated again and checked against the Datasets when it saved them. "AI Analysis" stands over everything
// the agent wrote, with its name and the date; that text may interpret, cite or disagree.
//
// What it can use. `update.data.toolResults[]`: id, tool, toolVersion, sampleUID, sample, quantity, harmonic, method, unit,
// temperatureK, currentRmsA, frequencyHz, state (conclusion, leaning, candidate, cannotJudge), summary[] (the tool's words),
// points[] {angleDeg, value, error, device, dataset {id, revision}}, notes[].
(function () {
  const R = (window.Research = window.Research || {});
  const { esc } = R;
  const list = (value) => (Array.isArray(value) ? value : []);

  // An update that only adds results (`topics submit --tool-result`): SpinLab wrote all of it, and it judges nothing.
  R.onlyAddsResults = (data) => !!data && !data.screening && !list(data.claims).length && !list(data.evidence).length && list(data.toolResults).length > 0;
  R.resultsMeta = (update) => `<p class="rs-card-meta">${mark("spinlab", "SpinLab Computed")} · ${esc(R.date(update.data.createdAt))}</p>`;

  const mark = (who, text) => `<span class="rs-prov rs-prov-${who}" data-provenance="${who}">${text}</span>`;

  R.aiMark = (update) => `<p class="rs-origin">${mark("ai", "AI Analysis")} ${esc(update.data.author?.name || "Unknown author")} · ${esc(R.date(update.data.createdAt))}</p>`;

  // Only the update's own page gives a result an anchor: links from claims lead there, and no page has an id twice.
  function result(ctx, update, r, anchor) {
    const sample = list(update.data.samples).find((x) => x.uid === r.sampleUID) || { uid: r.sampleUID, name: r.sample };
    const conditions = [R.num(r.temperatureK, "K"), R.num(Number(r.currentRmsA) * 1000, "mA"), r.frequencyHz ? R.num(r.frequencyHz, "Hz") : ""].filter(Boolean);
    const [answer, ...rest] = list(r.summary);
    const errors = list(r.points).some((p) => p.error !== null && p.error !== undefined);
    return `<article class="rs-tool"${anchor ? ` id="tool-${esc(r.id)}"` : ""} data-tool="${esc(r.id)}">
      <p class="rs-origin">${esc(r.id)}</p>
      <h3>${R.sampleChip(sample)} · ${esc(r.quantity)}(${esc(r.harmonic)}ω) ${esc(r.method)} · ${conditions.map(esc).join(" · ")}</h3>
      <p class="rs-tool-answer">${esc(answer)}</p>
      <ul class="rs-limits">${rest.concat(list(r.notes)).map((line) => `<li>${esc(line)}</li>`).join("")}</ul>
      <details class="rs-details"><summary>Values used (${list(r.points).length})</summary><div class="rs-screen-at"><table class="rs-screen-values">
        <thead><tr><th scope="col">Angle</th><th scope="col">${esc(r.quantity)} (${esc(r.unit)})</th>${errors ? `<th scope="col">±</th>` : ""}<th scope="col">Dataset</th></tr></thead>
        <tbody>${list(r.points).map((p) => {
          const state = R.datasetMark(ctx.status, p.dataset || {});
          return `<tr><th scope="row">${esc(p.angleDeg)}°</th><td>${esc(R.num(p.value))}</td>${errors ? `<td>${esc(R.num(p.error))}</td>` : ""}<td>${esc(p.dataset?.id)} r${esc(p.dataset?.revision)}${state ? ` · ${R.chip("warn", state.text)}` : ""}</td></tr>`;
        }).join("")}</tbody></table></div></details></article>`;
  }

  // A claim can cite a result of its own update by the id; empty when there is none.
  R.toolEvidence = (ctx, update, id) => {
    const r = list(update.data.toolResults).find((x) => x.id === id);
    return r ? `<li class="rs-evidence"><a href="${esc(`${R.updateHref(ctx.topicId, update.id)}#tool-${id}`)}">SpinLab ${esc(id)}</a> ${esc(list(r.summary)[0])}</li>` : "";
  };

  // The results of `tool symmetry` in these updates, the newest first and each id once.
  R.symmetrySection = (ctx, updates, { anchor = false } = {}) => {
    const head = `<div class="rs-analysis-head"><div class="rs-analysis-title"><h2 id="sym-h">Symmetry</h2>${mark("spinlab", "SpinLab Computed")}</div><span class="rs-analysis-engine">Symmetry Analysis</span></div>`;
    const seen = new Set();
    const results = [...updates].reverse().filter((u) => u.data).flatMap((u) => list(u.data.toolResults).map((r) => [u, r]))
      .filter(([, r]) => r.tool === "symmetry" && !seen.has(r.id) && seen.add(r.id));
    return results.length
      ? `<section class="rs-analysis-section" aria-labelledby="sym-h" data-section="symmetry">${head}${results.map(([u, r]) => result(ctx, u, r, anchor)).join("")}</section>`
      : `<section class="rs-analysis-section" aria-labelledby="sym-h" data-section="symmetry" data-empty="true" hidden>${head}<p class="rs-empty">No symmetry analyses published for this topic yet.</p></section>`;
  };

  function compareResult(ctx, update, r, anchor) {
    const conditions = [
      r.comparisonVariable ? `by ${r.comparisonVariable}${r.comparisonVariableUnit ? ` (${r.comparisonVariableUnit})` : ""}` : "",
      r.substrate || "",
      r.comparisonVariable && String(r.comparisonVariable).toLowerCase() === "temperature" ? "" : R.num(r.temperatureK, "K"),
      R.num(Number(r.currentRmsA) * 1000, "mA"),
      r.frequencyHz ? R.num(r.frequencyHz, "Hz") : "",
    ].filter(Boolean);
    const [answer, ...rest] = list(r.summary);
    const sampleMap = new Map(list(update.data.samples).map((x) => [x.uid, x]));
    return `<article class="rs-tool"${anchor ? ` id="tool-${esc(r.id)}"` : ""} data-tool="${esc(r.id)}">
      <p class="rs-origin">${esc(r.id)}</p>
      <h3>${esc(r.quantity)}(${esc(r.harmonic)}ω) ${esc(r.method)} · ${conditions.map(esc).join(" · ")}</h3>
      <p class="rs-tool-answer">${esc(answer)}</p>
      <ul class="rs-limits">${rest.concat(list(r.notes)).map((line) => `<li>${esc(line)}</li>`).join("")}</ul>
      <details class="rs-details"><summary>Values used (${list(r.points).length})</summary><div class="rs-screen-at"><table class="rs-screen-values">
        <thead><tr><th scope="col">Group</th><th scope="col">Sample</th><th scope="col">${esc(r.quantity)} (${esc(r.unit)})</th><th scope="col">Dataset</th></tr></thead>
        <tbody>${list(r.points).map((p) => {
          const sample = sampleMap.get(p.sampleUID) || { uid: p.sampleUID || r.sampleUID, name: p.sample || r.sample };
          const state = R.datasetMark(ctx.status, p.dataset || {});
          return `<tr><th scope="row">${esc(p.groupLabel || (p.variableValue !== null && p.variableValue !== undefined ? String(p.variableValue) : ""))}</th><td>${R.sampleChip(sample)}</td><td>${esc(R.num(p.value))}</td><td>${esc(p.dataset?.id)} r${esc(p.dataset?.revision)}${state ? ` · ${R.chip("warn", state.text)}` : ""}</td></tr>`;
        }).join("")}</tbody></table></div></details></article>`;
  }

  // The results of `analyze compare` in these updates, the newest first and each id once.
  R.compareSection = (ctx, updates, { anchor = false } = {}) => {
    const head = `<div class="rs-analysis-head"><div class="rs-analysis-title"><h2 id="cmp-h">Compare</h2>${mark("spinlab", "SpinLab Computed")}</div><span class="rs-analysis-engine">Comparison Tool</span></div>`;
    const seen = new Set();
    const results = [...updates].reverse().filter((u) => u.data).flatMap((u) => list(u.data.toolResults).map((r) => [u, r]))
      .filter(([, r]) => r.tool === "compare" && !seen.has(r.id) && seen.add(r.id));
    return results.length
      ? `<section class="rs-analysis-section" aria-labelledby="cmp-h" data-section="compare">${head}${results.map(([u, r]) => compareResult(ctx, u, r, anchor)).join("")}</section>`
      : `<section class="rs-analysis-section" aria-labelledby="cmp-h" data-section="compare" data-empty="true" hidden>${head}<p class="rs-empty">No comparison analyses published for this topic yet.</p></section>`;
  };
})();
