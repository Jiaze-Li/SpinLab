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

  const TITLE = { symmetry: "Symmetry" };
  const mark = (who, text) => `<span class="rs-prov rs-prov-${who}" data-provenance="${who}">${text}</span>`;

  R.aiMark = (update) => `<p class="rs-origin">${mark("ai", "AI Analysis")} ${esc(update.data.author?.name || "Unknown author")} · ${esc(R.date(update.data.createdAt))}</p>`;

  function result(ctx, update, r) {
    const sample = list(update.data.samples).find((x) => x.uid === r.sampleUID) || { uid: r.sampleUID, name: r.sample };
    const conditions = [R.num(r.temperatureK, "K"), R.num(Number(r.currentRmsA) * 1000, "mA"), r.frequencyHz ? R.num(r.frequencyHz, "Hz") : ""].filter(Boolean);
    const [answer, ...rest] = list(r.summary);
    const errors = list(r.points).some((p) => p.error !== null && p.error !== undefined);
    return `<article class="rs-tool" id="tool-${esc(r.id)}" data-tool="${esc(r.id)}">
      <p class="rs-origin">${mark("spinlab", "SpinLab Computed")} ${esc(r.id)}</p>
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

  // One section for each tool; `items` are pairs of an update and a result of it.
  const sections = (ctx, items) => [...new Set(items.map(([, r]) => r.tool))].map((tool) => `<section aria-labelledby="tool-h-${esc(tool)}" data-section="${esc(tool)}">
    <h2 id="tool-h-${esc(tool)}">${esc(TITLE[tool] || tool)}</h2>${items.filter(([, r]) => r.tool === tool).map(([u, r]) => result(ctx, u, r)).join("")}</section>`).join("");

  // The calculated part of one report; empty when it has none.
  R.toolSection = (ctx, update) => sections(ctx, list(update.data.toolResults).map((r) => [update, r]));

  // All calculated results of a topic, the newest first and each id once.
  R.topicToolSection = (ctx, updates) => {
    const seen = new Set();
    return sections(ctx, [...updates].reverse().filter((u) => u.data).flatMap((u) => list(u.data.toolResults).map((r) => [u, r])).filter(([, r]) => !seen.has(r.id) && seen.add(r.id)));
  };
})();
