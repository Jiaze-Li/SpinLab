// Research topic pages: claims, evidence and the synthesis lists.
// A claim leads to its evidence: Sample, device, Dataset revision, method, parameters and figure.
(function () {
  const R = (window.Research = window.Research || {});
  const { esc } = R;

  const chip = (cls, text) => `<span class="rs-chip rs-chip-${cls}">${esc(text)}</span>`;
  R.chip = chip;
  R.updateHref = (topicId, updateId) => R.href({ topic: topicId, update: updateId });
  const enc = (v) => (v === null || v === undefined || v === "" ? "-" : v);
  R.figureHref = (topicId, updateId, fig) =>
    `${R.href({ topic: topicId, update: updateId, k: fig.kind, s: enc(fig.sampleUID), t: enc(fig.temperatureK), d: enc(R.devices(fig)), h: enc(fig.harmonic), v: fig.view })}#figures`;

  const findUpdate = (ctx, id) => ctx.updates.find((u) => u.id === id);
  R.findClaim = (ctx, ref) => {
    const update = findUpdate(ctx, ref?.updateID);
    const claim = update?.data?.claims?.find((c) => c.id === ref.claimID);
    return { update, claim };
  };

  // Evidence that rests on a revised or missing Dataset.
  R.evidenceMarks = (ctx, evidence) =>
    (evidence.datasets || []).map((d) => R.datasetMark(ctx.status, d)).filter(Boolean);

  // Who a number is from (`numberSource` in ResearchTopicModels.swift): only SpinLab writes `computed`; any other number,
  // also of an update saved before that field existed, is what the agent entered.
  R.evidenceSource = (ev) => {
    if (ev.computed) return `Computed by SpinLab · algorithm ${ev.computed.algorithm} · signal ${ev.computed.signal}`;
    const has = (v) => v !== null && v !== undefined;
    return has(ev.quantity) || has(ev.value) ? "Entered by the agent, not verified" : "";
  };

  function renderEvidence(ctx, update, id) {
    const ev = (update.data.evidence || []).find((e) => e.id === id);
    if (!ev && R.toolEvidence(ctx, update, id)) return R.toolEvidence(ctx, update, id);
    if (!ev) return `<li class="rs-evidence rs-evidence-bad">Evidence ${esc(id)} is listed but missing from this update.</li>`;
    const sample = (update.data.samples || []).find((s) => s.uid === ev.sampleUID);
    const webId = sample?.webSampleID;
    const who = webId && R.isPublished(webId)
      ? `<a href="${esc(R.libraryHref(webId))}" title="Open this Sample in the Library">${esc(ev.sample || sample.name)}</a>`
      : `${esc(ev.sample || "Unknown Sample")} <span class="rs-muted">(not on this site)</span>`;
    const marks = R.evidenceMarks(ctx, ev);
    const datasets = (ev.datasets || []).map((d) => {
      const mark = R.datasetMark(ctx.status, d);
      return `<span class="rs-dataset${mark ? ` rs-dataset-${mark.kind}` : ""}">${esc(d.id)} r${esc(d.revision)}${mark ? ` · ${esc(mark.text)}` : ""}</span>`;
    }).join(" ");
    const params = Object.entries(ev.parameters || {}).map(([k, v]) => `${esc(k)}: ${esc(v)}`).join(" · ");
    const figs = (ev.figures || []).map((fid) => (update.data.figures || []).find((f) => f.id === fid)).filter(Boolean)
      .map((f) => `<a href="${esc(R.figureHref(ctx.topicId, update.id, f))}">${esc(R.VIEW[f.view] || f.view)} figure</a>`).join(" · ");
    const value = ev.value === null || ev.value === undefined ? "" : `${esc(ev.quantity)} = <strong>${esc(R.num(ev.value, ev.unit))}</strong>`;
    const source = R.evidenceSource(ev);
    const method = ev.method ?? (ev.computed && ev.quantity === "Hc" ? "midpoint crossing" : "unknown");
    return `<li class="rs-evidence${marks.length ? " rs-evidence-flag" : ""}" id="evidence-${esc(update.id)}-${esc(ev.id)}">
      <div class="rs-evidence-head"><strong>${who}</strong> · ${esc(ev.device ?? "device ?")} · ${esc(R.num(ev.temperatureK, "K"))} · ${esc(ev.harmonic ?? "?")}ω
        ${value ? ` · ${value}` : ` · ${esc(ev.quantity ?? "")}`}</div>
      ${source ? `<div class="rs-evidence-line rs-number-source">${esc(source)}</div>` : ""}
      <div class="rs-evidence-line">Method ${esc(method)} · ${esc(R.mA(ev.currentRmsA))} at ${esc(R.num(ev.frequencyHz, "Hz"))}</div>
      <div class="rs-evidence-line">Datasets ${datasets || "none recorded"}</div>
      ${params ? `<div class="rs-evidence-line">${params}</div>` : ""}
      ${figs ? `<div class="rs-evidence-line">${figs}</div>` : `<div class="rs-evidence-line rs-muted">No figure for this evidence.</div>`}
    </li>`;
  }

  function evidenceList(ctx, update, ids, label, open) {
    if (!ids.length) return "";
    const flagged = ids.filter((id) => {
      const ev = (update.data.evidence || []).find((e) => e.id === id);
      return ev && R.evidenceMarks(ctx, ev).length;
    }).length;
    return `<details class="rs-details"${open ? " open" : ""}><summary>${esc(label)} (${ids.length})${flagged ? ` ${chip("warn", `${flagged} on changed Datasets`)}` : ""}</summary>
      <ul class="rs-evidence-list">${ids.map((id) => renderEvidence(ctx, update, id)).join("")}</ul></details>`;
  }

  R.evidenceBlock = evidenceList;

  // A Sample of a batch: a link to its Library record, or a plain statement that the site does not hold it.
  // The export is never widened for it (the Library lists only what SpinLab published).
  R.sampleChip = (sample) => {
    const name = esc(sample.name || sample.uid);
    return sample.webSampleID && R.isPublished(sample.webSampleID)
      ? `<a class="rs-sample" href="${esc(R.libraryHref(sample.webSampleID))}" title="Open this Sample in the Library">${name}</a>`
      : `<span class="rs-sample rs-sample-off" title="This Sample is not published on this site">${name} <span class="rs-muted">(not on this site)</span></span>`;
  };

  // A later claim that revises or overturns this one, so that a claim is never shown as standing when the topic has
  // moved on, whatever an update's synthesis lists.
  R.revisedLater = (ctx, updateID, claimID) => {
    for (const update of ctx.updates) {
      for (const claim of update.data?.claims || []) {
        if (!["revises", "overturns"].includes(claim.change)) continue;
        if ((claim.against || []).some((r) => r.updateID === updateID && r.claimID === claimID)) return { update, claim };
      }
    }
    return null;
  };
  const revisedMark = (ctx, updateID, claimID) => {
    const later = R.revisedLater(ctx, updateID, claimID);
    if (!later) return "";
    const href = R.updateHref(ctx.topicId, later.update.id) + `#claim-${later.claim.id}`;
    return `<span class="rs-revised">${chip("warn", "Revised later")} <a href="${esc(href)}">${esc(later.claim.change === "overturns" ? "overturned by" : "revised by")} “${esc(later.claim.text)}” (${esc(R.date(later.update.data.createdAt))})</a></span>`;
  };

  // A claim as it stands in one update.
  R.renderClaim = (ctx, update, claim, { openCounter = false } = {}) => {
    const against = (claim.against || []).map((ref) => {
      const found = R.findClaim(ctx, ref);
      const verb = (R.CHANGE[claim.change] || "Relates to").replace(" earlier claim", "");
      if (!found.claim) return `<p class="rs-against">${esc(verb)} an earlier claim that is not available (${esc(ref.updateID)} ${esc(ref.claimID)}).</p>`;
      return `<p class="rs-against">${esc(verb)} <a href="${esc(R.updateHref(ctx.topicId, ref.updateID) + `#claim-${ref.claimID}`)}">“${esc(found.claim.text)}”</a> <span class="rs-muted">(${esc(R.date(found.update.data.createdAt))})</span></p>`;
    }).join("");
    const limits = (claim.limits || []).length ? `<ul class="rs-limits">${claim.limits.map((l) => `<li>${esc(l)}</li>`).join("")}</ul>` : "";
    return `<article class="rs-claim rs-claim-${esc(claim.state)}" id="claim-${esc(claim.id)}">
      <div class="rs-claim-top">${chip(claim.state, R.STATE[claim.state] || claim.state)}${claim.change && claim.change !== "new" ? chip("change", R.CHANGE[claim.change] || claim.change) : ""}</div>
      <p class="rs-claim-text">${esc(claim.text)}</p>
      ${revisedMark(ctx, update.id, claim.id)}
      ${against}
      ${limits}
      ${claim.scope ? `<details class="rs-details rs-scope"><summary>Measurement conditions</summary><p>${esc(claim.scope)}</p></details>` : ""}
      ${evidenceList(ctx, update, claim.counterEvidence || [], "Counterexamples", openCounter)}
      ${evidenceList(ctx, update, claim.evidence || [], "Evidence", false)}
    </article>`;
  };

  // A claim named by a synthesis list, possibly from an older update.
  R.renderRef = (ctx, ref, latestId) => {
    const found = R.findClaim(ctx, ref);
    if (!found.claim) {
      const why = found.update?.problem || `Claim ${ref?.claimID ?? "?"} of update ${ref?.updateID ?? "?"} is not available.`;
      return `<li class="rs-ref rs-ref-bad">${esc(why)}</li>`;
    }
    const older = ref.updateID !== latestId;
    return `<li class="rs-ref"><div>${chip(found.claim.state, R.STATE[found.claim.state] || found.claim.state)} <span class="rs-ref-text">${esc(found.claim.text)}</span></div>
      ${revisedMark(ctx, ref.updateID, ref.claimID)}
      <div class="rs-ref-meta"><a href="${esc(R.updateHref(ctx.topicId, ref.updateID) + `#claim-${ref.claimID}`)}">${older ? `From ${esc(R.date(found.update.data.createdAt))}: ` : ""}claim, limits and evidence</a></div></li>`;
  };
})();
