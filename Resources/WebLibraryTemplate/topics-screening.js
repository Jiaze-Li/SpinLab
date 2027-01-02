// Research topic pages: published screening results (`screening` of an update, written by `topics screen-approve`).
// SpinLab chose the Samples and wrote every number; an AI chose the conditions and approved; the researcher has not
// looked until they say so here. That mark stays in this browser (`spinlab.screening.checked.v1`), like News read marks.
//
// THE TEMPLATE of a screening result is this file (looks: "Screening results" in topics.css). It only reads, so it can be
// changed or replaced without touching storage, the engine or the approval. Keep three names, which topics.js calls:
// `screeningSection(loaded)`, the section of the topic page; `screeningReport(ctx, update)`, the body of a result's page;
// `screeningMeta` and `screeningBadge`, its head. A change reaches the site with the next publish
// of the whole site, not with that of a topic. To see it: docs/WEB_LIBRARY.md, Checks.
//
// What it can use. `update.data.screening` (ResearchScreening.swift):
//   task, question, rule                 the label, the researcher's words and, when the plan gives them, their conditions
//   conditions[], comparedWithin         the conditions with their limits, and what counts as measured alike
//   rounds[]                             conditions, reason, at, matches[] (names), cannotJudge, nonMatches (numbers)
//   matches[]                            sampleUID, sample, substrate, angles, anglesRepeated, caveats[], measurements[]:
//                                        at, because[], columns[], rows[] {angle, cells[]}, figures[] (figure ids)
//   cannotJudge[] {sampleUID, sample, because[]}, nonMatches (a number), notes[]
// `update.data`: createdAt, planRevision, samples[] (webSampleID links to the Library), figures[] (image, data, caption,
// harmonic, temperatureK, devices, conditions). `ctx.status.data.screenings[update.id]`: state, added, revised, gone.
(function () {
  const R = (window.Research = window.Research || {});
  const { esc } = R;
  const KEY = "spinlab.screening.checked.v1";
  const idOf = (ctx, update) => `${ctx.topicId}/${update.id}`;
  const checkedSet = () => {
    try { return new Set(JSON.parse(localStorage.getItem(KEY) || "[]")); } catch { return new Set(); }
  };
  const isChecked = (ctx, update) => checkedSet().has(idOf(ctx, update));
  R.screeningCheck = (ctx, update) => {
    const set = checkedSet();
    if (!set.delete(idOf(ctx, update))) set.add(idOf(ctx, update));
    try { localStorage.setItem(KEY, JSON.stringify([...set])); } catch { /* private mode */ }
  };
  R.screeningBadge = (ctx, update) => (isChecked(ctx, update) ? "Checked by you" : "AI checked · not yet by you");

  const count = (n, one, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;
  const list = (value) => (Array.isArray(value) ? value : []);
  const counts = (s) => `<strong>${count(list(s.matches).length, "Sample")} match${list(s.matches).length === 1 ? "es" : ""}</strong> · ${list(s.cannotJudge).length} cannot be judged · ${Number(s.nonMatches) || 0} do not match`;
  const stale = (ctx, update) => {
    const entry = ctx.status?.status === "ok" ? (ctx.status.data.screenings || {})[update.id] : null;
    if (entry?.state !== "changed") return "";
    const what = [[entry.added, "added"], [entry.revised, "revised"], [entry.gone, "gone"]].filter(([n]) => n).map(([n, word]) => `${n} ${word}`).join(", ");
    return `May be out of date: the measurements changed since (${what}).`;
  };

  // Empty when the result was found with the researcher's own conditions, or when the plan gave none.
  const departs = (s) => {
    const words = (text) => String(text || "").toLowerCase().replace(/\s+/g, "");
    const used = list(s.rounds)[list(s.rounds).length - 1]?.conditions;
    return s.rule && words(s.rule) !== words(used) ? `Not screened with your rule ${s.rule}. The AI used ${used}.` : "";
  };

  // The first section of a topic: one card per task with its newest result; older ones stay below it. A task is its label and
  // its question: when the researcher asks something else under the same label, the old answers keep a card of their own.
  R.screeningSection = (loaded) => {
    const ctx = { topicId: loaded.topic.id, status: loaded.status };
    const tasks = new Map();
    for (const update of loaded.updates.filter((u) => u.data?.screening).reverse()) {
      const key = `${String(update.data.screening.task).toLowerCase()}|${update.data.screening.question}`;
      tasks.set(key, [...(tasks.get(key) || []), update]);
    }
    const sectionHead = `<div class="rs-analysis-head"><div class="rs-analysis-title"><h2 id="scr-h">Screening</h2><span class="rs-prov rs-prov-spinlab" data-provenance="spinlab">SpinLab Computed</span></div><span class="rs-analysis-engine">Screening Engine</span></div>`;
    if (!tasks.size) {
      return `<section class="rs-analysis-section" aria-labelledby="scr-h" data-section="screening" data-empty="true" hidden>${sectionHead}<p class="rs-empty">No screening runs published for this topic yet.</p></section>`;
    }
    const link = (u) => esc(R.updateHref(ctx.topicId, u.id));
    return `<section class="rs-analysis-section" aria-labelledby="scr-h" data-section="screening">${sectionHead}
      <ul class="rs-analysis-rows">${[...tasks.values()].map(([newest, ...older]) => {
        const s = newest.data.screening;
        const names = list(s.matches).map((m) => esc(m.sample)).join(", ");
        const old = stale(ctx, newest);
        const checked = isChecked(ctx, newest);
        const lastRound = list(s.rounds)[list(s.rounds).length - 1] || {};
        const ruleText = s.rule || lastRound.conditions || "";
        return `<li class="rs-analysis-row" data-task="${esc(s.task)}">
          <div class="rs-analysis-main">
            <div class="rs-analysis-row-title">
              <h3><a href="${link(newest)}">${esc(s.question)}</a></h3>
              ${ruleText ? `<code class="rs-rule-chip">${esc(ruleText)}</code>` : ""}
            </div>
            <div class="rs-analysis-row-meta">
              <span>${counts(s)}</span>
              ${names ? `<span class="rs-sep" aria-hidden="true">·</span><span>${names}</span>` : ""}
              <span class="rs-sep" aria-hidden="true">·</span>
              <button type="button" class="rs-verify-btn${checked ? " is-verified" : ""}" data-verify-task="${esc(newest.id)}" aria-pressed="${checked}">${esc(R.screeningBadge(ctx, newest))}</button>
            </div>
            ${[departs(s), old].filter(Boolean).map((note) => `<p class="rs-note rs-note-warn">${esc(note)}</p>`).join("")}
            ${older.length ? `<details class="rs-details"><summary>Earlier results (${older.length})</summary><ul class="rs-limits">${older.map((u) =>
              `<li><a href="${link(u)}">${esc(R.date(u.data.createdAt))}</a> · ${counts(u.data.screening)}</li>`).join("")}</ul></details>` : ""}
          </div>
          <div class="rs-analysis-aside">
            <span class="rs-analysis-date">Task ${esc(s.task)} · ${esc(R.date(newest.data.createdAt))}</span>
          </div>
        </li>`;
      }).join("")}</ul></section>`;
  };

  R.screeningMeta = (ctx, update) => {
    const plan = Number.isSafeInteger(update.data.planRevision) && update.data.planRevision > 0 ? ` · Research Plan v${update.data.planRevision}` : "";
    return `<p class="rs-card-meta"><span class="rs-prov rs-prov-spinlab" data-provenance="spinlab">SpinLab Computed</span> · Screening task ${esc(update.data.screening.task)} · ${esc(R.date(update.data.createdAt))}${plan}</p>`;
  };

  function measurement(ctx, update, m) {
    const figures = list(m.figures).map((id) => list(update.data.figures).find((f) => f.id === id)).filter((f) => f && R.safeRel(f.image));
    return `<div class="rs-screen-at"><h4>${esc(m.at)}</h4>
      <table class="rs-screen-values"><thead><tr><th scope="col">Angle</th>${list(m.columns).map((c) => `<th scope="col">${esc(c)}</th>`).join("")}</tr></thead>
        <tbody>${list(m.rows).map((row) => `<tr><th scope="row">${esc(row.angle)}</th>${list(row.cells).map((c) => `<td>${esc(c)}</td>`).join("")}</tr>`).join("")}</tbody></table>
      <ul class="rs-limits">${list(m.because).map((line) => `<li>${esc(line)}</li>`).join("")}</ul>
      ${figures.length ? `<div class="rs-screen-figs">${figures.map((f) => `<a href="${esc(R.figureHref(ctx.topicId, update.id, f))}"><img loading="lazy" src="${esc(`./research/${ctx.topicId}/updates/${update.id}/${f.image}`)}" alt="${esc(f.caption || R.plotLabel(f))}" /></a>`).join("")}</div>` : ""}</div>`;
  }

  R.screeningReport = (ctx, update) => {
    const s = update.data.screening;
    const samples = list(update.data.samples);
    const old = stale(ctx, update);
    const last = list(s.rounds)[list(s.rounds).length - 1] || {};
    return `<p class="rs-summary">${counts(s)}</p>
      ${[departs(s), old].filter(Boolean).map((note) => `<p class="rs-note rs-note-warn">${esc(note)}</p>`).join("")}
      <p><button type="button" class="rs-plan-open" data-checked aria-pressed="${isChecked(ctx, update)}">${isChecked(ctx, update) ? "Undo: not checked by me" : "I have checked this result"}</button>
        <span class="rs-note">Kept in this browser only.</span></p>
      <section aria-labelledby="how-h" data-section="conditions"><h2 id="how-h">How it was screened</h2>
        <p><code>${esc(last.conditions)}</code></p>
        <ul class="rs-limits">${list(s.conditions).map((c) => `<li>${esc(c)}</li>`).join("")}<li>Compared only within ${esc(s.comparedWithin)}</li></ul>
        <details class="rs-details"${list(s.rounds).length > 1 ? " open" : ""}><summary>What the AI tried (${count(list(s.rounds).length, "round")})</summary>
          <ol class="rs-limits rs-rounds">${list(s.rounds).map((r) => `<li><code>${esc(r.conditions)}</code> · ${esc(list(r.matches).length)} match, ${esc(r.cannotJudge)} cannot be judged
            ${r.reason ? `<br>Changed because: ${esc(r.reason)}` : ""}${list(r.matches).length ? `<br><span class="rs-muted">${list(r.matches).map(esc).join(", ")}</span>` : ""}</li>`).join("")}</ol></details></section>
      <section aria-labelledby="match-h" data-section="matches"><h2 id="match-h">Matches (${list(s.matches).length})</h2>
        ${list(s.matches).map((m) => `<article class="rs-screen-match" data-sample="${esc(m.sampleUID)}"><h3>${R.sampleChip(samples.find((x) => x.uid === m.sampleUID) || { uid: m.sampleUID, name: m.sample })}</h3>
          <p class="rs-card-meta">${esc(m.substrate)} · ${count(Number(m.angles) || 0, "angle")}, ${Number(m.anglesRepeated) || 0} measured more than once${list(m.caveats).map((c) => ` · ${esc(c)}`).join("")}</p>
          ${list(m.measurements).map((x) => measurement(ctx, update, x)).join("")}</article>`).join("") || `<p class="rs-empty">No Sample matches.</p>`}</section>
      <section aria-labelledby="unsure-h" data-section="cannot-judge"><h2 id="unsure-h">Cannot be judged (${list(s.cannotJudge).length})</h2>
        ${list(s.cannotJudge).length ? `<ul class="rs-limits">${s.cannotJudge.map((o) => `<li><strong>${esc(o.sample)}</strong>: ${list(o.because).map(esc).join("; ")}</li>`).join("")}</ul>` : `<p class="rs-muted">None.</p>`}
        ${list(s.notes).map((n) => `<p class="rs-note">${esc(n)}</p>`).join("")}</section>`;
  };
})();
