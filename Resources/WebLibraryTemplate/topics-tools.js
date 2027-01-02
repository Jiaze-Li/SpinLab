// Research topic pages: what SpinLab calculated stands apart from what an AI wrote. This file writes both marks, so no text of
// an update can. "SpinLab Computed" is only for `toolResults` of an update (ResearchToolResult.swift): results of an analysis
// tool that SpinLab calculated again and checked against the Datasets when it saved them. "AI Analysis" stands over everything
// the agent wrote, with its name and the date; that text may interpret, cite or disagree.
//
// What it can use, the same for every analysis. `update.data.toolResults[]`: id, tool, title, toolVersion, sampleUID, sampleUIDs[] (only for several Samples), sample, quantity, method,
// conditions[] ("harmonic 3"), state, summary[] (the analysis's own words), sources[] (formula and paper), table (the values that went in:
// a line with the columns, then one for each row, separated by commas; `source` is the Dataset), datasets[] {id, revision}.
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
    const uids = list(r.sampleUIDs).length ? r.sampleUIDs : [r.sampleUID];
    const samples = uids.map((uid) => list(update.data.samples).find((x) => x.uid === uid) || { uid, name: uids.length > 1 ? uid : r.sample });
    const [answer, ...rest] = list(r.summary);
    const [columns = [], ...rows] = String(r.table || "").split("\n").filter(Boolean).map((line) => line.split(","));
    const source = columns.indexOf("source");
    const cell = (value, index) => {
      if (index !== source) return esc(value === "" || Number.isNaN(Number(value)) ? value : R.num(Number(value)));
      const dataset = list(r.datasets).find((d) => d.id === value) || { id: value };
      const state = R.datasetMark(ctx.status, dataset);
      return `${esc(value)}${dataset.revision ? ` r${esc(dataset.revision)}` : ""}${state ? ` · ${R.chip("warn", state.text)}` : ""}`;
    };
    return `<article class="rs-tool"${anchor ? ` id="tool-${esc(r.id)}"` : ""} data-tool="${esc(r.id)}">
      <p class="rs-origin">${esc(r.id)}</p>
      <h3>${samples.map(R.sampleChip).join(" ")} · ${[`${r.quantity} ${r.method}`, ...list(r.conditions)].map(esc).join(" · ")}</h3>
      <p class="rs-tool-answer">${esc(answer)}</p>
      <ul class="rs-limits">${rest.concat(list(r.sources)).map((line) => `<li>${esc(line)}</li>`).join("")}</ul>
      ${rows.length ? `<details class="rs-details"><summary>Values used (${rows.length})</summary><div class="rs-screen-at"><table class="rs-screen-values">
        <thead><tr>${columns.map((name) => `<th scope="col">${esc(name === "source" ? "Dataset" : name.replaceAll("_", " "))}</th>`).join("")}</tr></thead>
        <tbody>${rows.map((row) => `<tr>${row.map((value, index) => `<td>${cell(value, index)}</td>`).join("")}</tr>`).join("")}</tbody></table></div></details>` : ""}</article>`;
  }

  // A claim can cite a result of its own update by the id; empty when there is none.
  R.toolEvidence = (ctx, update, id) => {
    const r = list(update.data.toolResults).find((x) => x.id === id);
    return r ? `<li class="rs-evidence"><a href="${esc(`${R.updateHref(ctx.topicId, update.id)}#tool-${id}`)}">SpinLab ${esc(id)}</a> ${esc(list(r.summary)[0])}</li>` : "";
  };

  // The analyses with results in these updates, by name.
  const tools = (updates) => [...new Set(updates.filter((u) => u.data).flatMap((u) => list(u.data.toolResults).map((r) => r.tool)))].sort();
  const heading = (tool) => tool.charAt(0).toUpperCase() + tool.slice(1);

  R.toolFilters = (updates) => tools(updates).map((tool) => `<button type="button" class="rs-filter-pill" data-filter="tool-${esc(tool)}">${esc(heading(tool))}</button>`).join("");

  // A section for each analysis, its results the newest first and each id once.
  R.toolSections = (ctx, updates, { anchor = false } = {}) => tools(updates).map((tool) => {
    const seen = new Set();
    const results = [...updates].reverse().filter((u) => u.data).flatMap((u) => list(u.data.toolResults).map((r) => [u, r]))
      .filter(([, r]) => r.tool === tool && !seen.has(r.id) && seen.add(r.id));
    if (!results.length) return "";
    return `<section class="rs-analysis-section" aria-labelledby="${esc(tool)}-h" data-section="tool-${esc(tool)}">
      <div class="rs-analysis-head"><div class="rs-analysis-title"><h2 id="${esc(tool)}-h">${esc(heading(tool))}</h2>${mark("spinlab", "SpinLab Computed")}</div><span class="rs-analysis-engine">${esc(results[0][1].title || "")}</span></div>
      ${results.map(([u, r]) => result(ctx, u, r, anchor)).join("")}</section>`;
  }).join("");
})();
