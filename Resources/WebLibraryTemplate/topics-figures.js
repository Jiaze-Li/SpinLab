// Research topic pages: all figures of one update, or of the whole topic (every readable update, newest first).
// A coverage table lists every combination (with its figures or its reason). Below it a viewer switches
// Plot, Sample, temperature, harmonic, device and view, zooms, and compares two values side by side.
// The selection lives in the address (k s t h d v, z, cmp, cv): it survives switching, zooming and Back.
(function () {
  const R = (window.Research = window.Research || {});
  const { esc } = R;
  const DIMS = [
    ["k", "Plot"], ["s", "Sample"], ["t", "Temperature"], ["h", "Harmonic"], ["d", "Device"], ["v", "View"],
  ];
  const norm = (value) => (value === null || value === undefined ? "" : String(value));
  const dimsOf = (f) => ({ k: f.kind, s: norm(f.sampleUID), t: norm(f.temperatureK), h: norm(f.harmonic), d: norm(R.devices(f)), v: f.view });
  // The pick among figures of one combination: the chosen update's, else the newest.
  const pick = (list, sel) => { const m = list.filter((f) => same(f, sel)); return (sel.u && m.find((f) => f._u === sel.u)) || (sel.u ? undefined : m[0]); };
  const same = (f, sel) => DIMS.every(([key]) => dimsOf(f)[key] === norm(sel[key]));
  const numeric = (a, b) => Number(a) - Number(b) || String(a).localeCompare(String(b));

  // `update` is one update (its own figures only) or null (the topic: the union over all readable updates).
  R.mountFigures = (host, ctx, update) => {
    const topicMode = !update;
    const scope = R.figureScope(ctx, update);
    const { figs, coverage, allFigs } = scope;
    const sampleName = (uid) => scope.names[uid] || uid;
    const updTitle = (id) => ctx.updates.find((u) => u.id === id)?.data?.title || id;
    const updLink = (id) => `<a href="${esc(R.updateHref(ctx.topicId, id))}">${esc(updTitle(id))}</a>`;
    const fileUrl = (f, rel) => `./research/${ctx.topicId}/updates/${f._u}/${rel}`;
    const label = {
      k: (v) => R.FIGURE_KIND[v] || v,
      s: (v) => (v === "" ? "All Samples" : sampleName(v)),
      t: (v) => (v === "" ? "Any temperature" : `${v} K`),
      h: (v) => (v === "" ? "Any harmonic" : `${v}ω`),
      d: (v) => (v === "" ? "Any device" : v),
      v: (v) => R.VIEW[v] || v,
    };

    if (!figs.length && !coverage.length) {
      host.innerHTML = topicMode ? `<p class="rs-empty">No update of this topic has figures.</p>` : `<p class="rs-empty">This update has no figures${update.data.kind === "correction" ? ": it corrects earlier text and draws nothing new" : ""}.</p>`;
      return;
    }

    // Values each control offers: from the figures of the chosen Plot and from the coverage rows (so a missing
    // combination can be chosen and explained).
    const optionsFor = (kind) => {
      const of = figs.filter((f) => f.kind === kind);
      const rows = kind === "loopOverlay" ? coverage : [];
      const out = {};
      for (const [key] of DIMS) {
        const values = new Set(of.map((f) => dimsOf(f)[key]));
        if (key === "s") rows.forEach((r) => values.add(norm(r.sampleUID)));
        if (key === "t") rows.forEach((r) => values.add(norm(r.temperatureK)));
        if (key === "h") rows.forEach((r) => values.add(norm(r.harmonic)));
        if (key === "d") rows.forEach((r) => values.add(norm(R.devices(r))));
        let list = [...values];
        if (key === "v") list = ["raw", "processed", "fit"].filter((v) => values.has(v));
        else if (key === "s") list.sort((a, b) => numeric(sampleName(a).replace(/\D+/g, ""), sampleName(b).replace(/\D+/g, "")));
        else list.sort(numeric);
        out[key] = list;
      }
      return out;
    };
    const kinds = [...new Set(figs.map((f) => f.kind))];
    const rank = (f) => (f.featured ? 0 : 1);
    const ordered = [...figs].sort((a, b) => rank(a) - rank(b));
    const lead = R.leadFigure((update || scope.latest)?.data);
    const first = figs.find((f) => f.id === lead?.id && f._u === (update || scope.latest)?.id) || ordered[0];
    const updatesWith = (list) => [...new Set(list.map((f) => f._u))];

    let sel = readSelection();
    function readSelection() {
      const p = R.params();
      const start = first ? dimsOf(first) : { k: "", s: "", t: "", h: "", d: "", v: "processed" };
      const out = { ...start };
      for (const [key] of DIMS) if (p.has(key)) out[key] = p.get(key) === "-" ? "" : p.get(key);
      out.u = topicMode ? p.get("u") || "" : "";
      out.z = p.get("z") || "";
      out.cmp = p.get("cmp") || "";
      out.cv = p.get("cv") || "";
      return out;
    }

    const optionsHtml = (values, key, current) =>
      values.map((v) => `<option value="${esc(v)}"${v === current ? " selected" : ""}>${esc(label[key](v))}</option>`).join("");

    // ---- skeleton: written once, so switching never moves the page --------------------------------
    const drawn = coverage.filter((c) => c.state === "drawn").length;
    const totals = topicMode
      ? `<p class="rs-figcount" id="rs-totals">${scope.total.samples} Sample${scope.total.samples === 1 ? "" : "s"} and ${scope.total.combinations} combination${scope.total.combinations === 1 ? "" : "s"} covered in ${scope.total.updates} update${scope.total.updates === 1 ? "" : "s"}; ${scope.addedBy ? `the latest update with coverage (${esc(scope.addedBy.data.title)})` : "no update"} added ${scope.added.samples} Sample${scope.added.samples === 1 ? "" : "s"} and ${scope.added.combinations} combination${scope.added.combinations === 1 ? "" : "s"}.</p>
        ${scope.unreadable.length ? `<p class="rs-error" role="alert">Not included: ${scope.unreadable.map((u) => esc(u.id)).join(", ")} could not be read, so these totals may be incomplete.</p>` : ""}`
      : "";
    host.innerHTML = `${totals}
      ${figs.length ? `<div id="rs-viewer" class="rs-viewer" aria-live="polite"></div>` : ""}
      ${!topicMode && coverage.length ? `<details class="rs-details rs-coverage"><summary>All measurements (${coverage.length})</summary>` : ""}
      <p class="rs-figcount">${figs.length} figure${figs.length === 1 ? "" : "s"}${coverage.length ? ` · ${coverage.length} ${topicMode ? "entries" : "combinations"}: ${drawn} drawn, ${coverage.length - drawn} not drawn` : ""}</p>
      ${coverage.length ? `<h3 class="rs-sub" id="coverage">Every combination</h3>
        <div class="rs-filters"><label class="rs-filter">Sample <select id="rs-cov-sample"><option value="">All Samples</option>${[...new Set(coverage.map((r) => r.sampleUID))].sort((a, b) => numeric(sampleName(a).replace(/\D+/g, ""), sampleName(b).replace(/\D+/g, ""))).map((u) => `<option value="${esc(u)}">${esc(sampleName(u))}</option>`).join("")}</select></label>
        <label class="rs-filter">Show <select id="rs-cov-filter"><option value="all">All combinations</option><option value="fig">With figures</option><option value="nofig">Without figures</option></select></label></div>
        <div id="rs-coverage"></div>` : ""}
      ${!topicMode && coverage.length ? "</details>" : ""}
      <div id="rs-zoom" class="rs-zoom" hidden></div>`;
    const viewer = host.querySelector("#rs-viewer");
    const zoom = host.querySelector("#rs-zoom");

    // ---- coverage table ---------------------------------------------------------------------------
    const covFigs = (row) => figs.filter((f) => f._u === row._u && (row.figures || []).includes(f.id));
    const figHref = (f) => (topicMode
      ? `${R.href({ topic: ctx.topicId, k: f.kind, s: norm(f.sampleUID) || "-", t: norm(f.temperatureK) || "-", d: norm(R.devices(f)) || "-", h: norm(f.harmonic) || "-", v: f.view, u: f._u })}#figures`
      : R.figureHref(ctx.topicId, f._u, f));
    const sampleOrder = (uid) => Number(sampleName(uid).replace(/\D+/g, "")) || 0;
    const rank4 = (r) => [sampleOrder(r.sampleUID), Number(r.temperatureK) || 0, Number(r.harmonic) || 0, norm(R.devices(r))];
    function renderCoverage() {
      const box = host.querySelector("#rs-coverage");
      if (!box) return;
      const filter = host.querySelector("#rs-cov-filter").value;
      const only = host.querySelector("#rs-cov-sample").value;
      const order = new Map(scope.readable.map((u, i) => [u.id, i]));
      const rows = coverage.filter((r) => (filter === "all" || (filter === "fig") === (covFigs(r).length > 0)) && (!only || r.sampleUID === only));
      // One row per entry, grouped by combination (newest update first inside a group): nothing is merged.
      rows.sort((a, b) => { const x = rank4(a), y = rank4(b); for (let i = 0; i < 4; i += 1) { const c = typeof x[i] === "string" ? x[i].localeCompare(y[i]) : x[i] - y[i]; if (c) return c; } return (order.get(a._u) ?? 0) - (order.get(b._u) ?? 0); });
      if (!rows.length) { box.innerHTML = `<p class="rs-empty">No combination matches.</p>`; return; }
      const counts = {};
      coverage.forEach((r) => { const k = scope.key(r); counts[k] = (counts[k] || 0) + 1; });
      box.innerHTML = `<table class="rs-table"><thead><tr><th>Sample</th><th>T</th><th>Harmonic</th><th>Device</th>${topicMode ? "<th>Update</th>" : ""}<th>Result</th><th>Figures</th></tr></thead><tbody>${rows.map((r) => {
        const fs = covFigs(r);
        const chips = fs.map((f) => `<a class="rs-viewchip" data-fig="${esc(f._u)}/${esc(f.id)}" href="${esc(figHref(f))}">${esc(R.VIEW[f.view] || f.view)}</a>`).join(" ");
        const cond = fs[0]?.conditions;
        const also = counts[scope.key(r)] > 1 ? ` <span class="rs-muted">· ${counts[scope.key(r)]} updates</span>` : "";
        return `<tr class="rs-cov-${esc(r.state)}"><td data-label="Sample">${esc(sampleName(r.sampleUID))}${also}</td><td data-label="T">${esc(R.num(r.temperatureK, "K"))}</td>
          <td data-label="Harmonic">${esc(r.harmonic ?? "?")}ω</td><td data-label="Device">${r.devices && r.devices.length ? esc(R.devices(r)) : r.device && r.device === r.referenceDevice ? `${esc(r.device)} alone` : `${esc(r.device ?? "?")} vs ${esc(r.referenceDevice ?? "?")}`}</td>
          ${topicMode ? `<td data-label="Update">${updLink(r._u)}</td>` : ""}
          <td data-label="Result">${R.chip(r.state === "drawn" ? "supported" : r.state === "fitFailure" || r.state === "notComparable" || r.state === "ambiguous" ? "uncertain" : "conflicting", R.COVERAGE[r.state] || r.state)}${r.reason ? `<div class="rs-reason">${esc(r.reason)}</div>` : ""}${topicMode && cond ? `<div class="rs-reason">${esc(R.mA(cond.currentRmsA))} at ${esc(R.num(cond.frequencyHz, "Hz"))}</div>` : ""}</td>
          <td data-label="Figures">${chips || `<span class="rs-muted">none</span>`}</td></tr>`;
      }).join("")}</tbody></table>`;
    }

    // ---- viewer -----------------------------------------------------------------------------------
    const findFigure = (list, s) => pick(list, s);
    const sameCombo = (r, s) => norm(r.sampleUID) === s.s && norm(r.temperatureK) === s.t && norm(r.harmonic) === s.h && norm(R.devices(r)) === s.d;
    const entriesOf = (s) => (s.k === "loopOverlay" ? coverage.filter((r) => sameCombo(r, s) && (!s.u || r._u === s.u)) : []);

    // Two Samples are only offered against each other on the same substrate. A Sample whose substrate is not
    // recorded is never assumed to match: it is left out and the viewer says so.
    const substrateOf = (uid) => scope.substrates[uid] || "";
    const comparableSample = (uid) => {
      const mine = substrateOf(sel.s);
      return !mine || (substrateOf(uid) && substrateOf(uid) === mine);
    };

    // What differs between the two panels, so a comparison never looks aligned when it is not.
    function alignNote(a, b, cmp) {
      if (!a || !b) return "";
      const ca = a.conditions || {};
      const cb = b.conditions || {};
      const diffs = [];
      const check = (name, x, y, fmt = (v) => v) => { if ((x ?? null) !== (y ?? null)) diffs.push(`${name}: ${fmt(x ?? "—")} vs ${fmt(y ?? "—")}`); };
      if (cmp !== "temperature") check("temperature", a.temperatureK, b.temperatureK, (v) => (v === "—" ? v : `${v} K`));
      check("harmonic", a.harmonic, b.harmonic, (v) => (v === "—" ? v : `${v}ω`));
      check("device", R.devices(a), R.devices(b));
      check("current", ca.currentRmsA, cb.currentRmsA, (v) => (v === "—" ? v : R.mA(v)));
      check("frequency", ca.frequencyHz, cb.frequencyHz, (v) => (v === "—" ? v : `${v} Hz`));
      check("method", ca.method, cb.method);
      check("view", a.view, b.view, (v) => R.VIEW[v] || v);
      if (cmp === "sample") {
        const sa = substrateOf(a.sampleUID);
        const sb = substrateOf(b.sampleUID);
        if (!sa || !sb || sa !== sb) diffs.push(`substrate: ${sa || "not recorded"} vs ${sb || "not recorded"}`);
      }
      return diffs.length
        ? `<p class="rs-note rs-note-warn rs-align" data-align="differs">Not measured under the same conditions — ${esc(diffs.join("; "))}.</p>`
        : `<p class="rs-note rs-align" data-align="same">Same ${cmp === "sample" ? `substrate (${esc(substrateOf(a.sampleUID))}), ` : ""}harmonic, device, current, frequency and method${cmp === "temperature" ? "; only the temperature differs" : ""}.</p>`;
    }

    function axisValues(axis, opts) {
      if (axis === "temperature") return opts.t.filter((v) => v !== "");
      if (axis === "sample") return opts.s.filter((v) => v !== "" && comparableSample(v));
      if (axis === "update") return updatesWith(allFigs);
      return [];
    }
    const axisKey = { temperature: "t", sample: "s" };
    const axisLabel = (axis, v) => (axis === "update" ? updTitle(v) : label[axisKey[axis]](v));

    // Show the two reported values only for a matched pair: one R_AHE for each device, of a Dataset drawn in this figure, at
    // its harmonic. What SpinLab computed carries the measured conditions of its own Dataset, a little different for every
    // sweep of the figure, so they are not compared. What an agent entered must state this figure's conditions.
    // Converting display units never changes the stored value or draws a scientific inference.
    function readout(f) {
      if (f.kind !== "loopOverlay" || !Array.isArray(f.devices) || f.devices.length !== 2
        || !f.devices.every((v) => typeof v === "string") || !f.sampleUID || !Number.isFinite(f.temperatureK)
        || !Number.isInteger(f.harmonic) || (f.datasets || []).some((ds) => R.datasetMark(ctx.status, ds))) return "";
      const data = ctx.updates.find((u) => u.id === f._u)?.data;
      const drawn = new Set((f.datasets || []).map((d) => d.id));
      const rows = (data?.evidence || []).filter((e) => e.figures?.includes(f.id) && e.quantity === "R_AHE"
        && e.sampleUID === f.sampleUID && e.harmonic === f.harmonic && (e.datasets || []).some((d) => drawn.has(d.id)));
      const near = (a, b) => Number.isFinite(a) && Number.isFinite(b) && Math.abs(a - b) <= 0.01 * Math.max(Math.abs(a), Math.abs(b));
      const stated = (e) => e.computed || (Math.abs(e.temperatureK - f.temperatureK) < 0.2
        && near(e.currentRmsA, f.conditions?.currentRmsA) && near(e.frequencyHz, f.conditions?.frequencyHz));
      const [a, b] = f.devices.map((device) => rows.find((e) => e.device === device));
      if (rows.length !== 2 || !a || !b || a === b || !a.method || a.method !== b.method
        || ![a, b].every((e) => e.unit === "Ω" && Number.isFinite(e.value) && !R.evidenceMarks(ctx, e).length && stated(e))) return "";
      const scale = { "Ω": 1, "mΩ": 1e3, "µΩ": 1e6, "μΩ": 1e6 }[f.unit];
      if (!Number.isFinite(scale)) return "";
      const name = (e) => e.device.replace(/deg$/, "°");
      const [sa, sb] = [a, b].map(R.evidenceSource);
      const source = sa === sb ? sa : `${name(a)}: ${sa} · ${name(b)}: ${sb}`;
      return `<div class="rs-values"><span>R<sub>AHE</sub> · ${esc(a.method)}</span>${[a, b].map((e) =>
        `<span>${esc(name(e))} <strong>${esc(Number((e.value * scale).toPrecision(4)))} ${esc(f.unit)}</strong></span>`).join("")}</div>
        <div class="rs-evidence-line rs-number-source">${esc(source)}</div>`;
    }

    function panel(tag, title, figure, selection) {
      if (!figure) return `<div class="rs-panel">${title ? `<div class="rs-panel-title">${tag} · ${esc(title)}</div>` : ""}${noFigure(selection)}</div>`;
      const ok = R.safeRel(figure.image);
      const src = fileUrl(figure, figure.image);
      const cond = figure.conditions || {};
      const dataLink = R.safeRel(figure.data) ? `<a href="${esc(fileUrl(figure, figure.data))}" target="_blank" rel="noopener">Curve values</a>` : "";
      // Entries of the same combination in other updates that failed or were not drawn: shown, never hidden.
      const others = topicMode ? entriesOf({ ...dimsOf(figure), u: "" }).filter((r) => r._u !== figure._u && r.state !== "drawn") : [];
      return `<figure class="rs-panel rs-fig">
        ${title ? `<div class="rs-panel-title">${tag} · ${esc(title)}</div>` : ""}
        ${ok ? `<button type="button" class="rs-fig-open" data-zoom="${tag}" aria-label="Zoom: ${esc(figure.caption)}"><img src="${esc(src)}" alt="${esc(figure.caption)}" loading="lazy" ${figure.width ? `width="${esc(figure.width)}" height="${esc(figure.height)}"` : ""} /></button>`
          : `<p class="rs-error" role="alert">The image path of this figure is not valid.</p>`}
        <figcaption>${readout(figure)}
          ${(figure.datasets || []).some((d) => R.datasetMark(ctx.status, d)) ? '<p class="rs-note-warn">Source data changed. Check the figure details.</p>' : ""}
          <details class="rs-details"><summary>Figure details · ${esc(R.plotLabel(figure))}</summary>
          <strong>${esc(figure.caption)}</strong>
          ${topicMode ? `<div class="rs-evidence-line">From update ${updLink(figure._u)}</div>` : ""}
          <div class="rs-evidence-line">${esc(R.VIEW[figure.view] || figure.view)} · ${esc(cond.method ?? "loops only")} · ${esc(R.mA(cond.currentRmsA))} at ${esc(R.num(cond.frequencyHz, "Hz"))} · ${esc(figure.repeats ?? "?")} repeat${figure.repeats === 1 ? "" : "s"} · unit ${esc(figure.unit ?? "?")}</div>
          <div class="rs-evidence-line">Datasets ${(figure.datasets || []).map((d) => {
            const m = R.datasetMark(ctx.status, d);
            return `<span class="rs-dataset${m ? ` rs-dataset-${m.kind}` : ""}">${esc(d.id)} r${esc(d.revision)}${m ? ` · ${esc(m.text)}` : ""}</span>`;
          }).join(" ") || "none (summary of several Samples)"}</div>
          ${dataLink ? `<div class="rs-evidence-line">${dataLink}</div>` : ""}</details>
          ${others.map((r) => `<div class="rs-evidence-line rs-late">${updLink(r._u)}: ${esc(R.COVERAGE[r.state] || r.state)}${r.reason ? ` — ${esc(r.reason)}` : ""}</div>`).join("")}
        </figcaption></figure>`;
    }

    function noFigure(selection) {
      const rows = entriesOf(selection);
      const others = figs.filter((f) => f.kind === selection.k && (!selection.u || f._u === selection.u) && DIMS.every(([key]) => key === "v" || dimsOf(f)[key] === norm(selection[key])));
      const switchTo = others.map((f) => `<button type="button" class="rs-btn" data-view="${esc(f.view)}"${topicMode ? ` data-u="${esc(f._u)}"` : ""}>Show ${esc((R.VIEW[f.view] || f.view).toLowerCase())}</button>`).join(" ");
      const why = rows.length
        ? rows.map((row) => `<p>${topicMode ? `${updLink(row._u)}: ` : ""}${R.chip("conflicting", R.COVERAGE[row.state] || row.state)} ${esc(row.reason || (row.state === "drawn" ? `No ${selection.v} figure was drawn for this combination.` : ""))}</p>`).join("")
        : "<p>No figure was drawn for this combination, and the update lists no reason.</p>";
      return `<div class="rs-nofig">${why}${switchTo ? `<p>${switchTo}</p>` : ""}</div>`;
    }

    function renderViewer() {
      if (!viewer) return;
      const opts = optionsFor(sel.k);
      const hidden = (key) => opts[key].length < 2 && (opts[key][0] ?? "") === "";
      const controls = DIMS.filter(([key]) => key === "k" ? kinds.length > 1 : !hidden(key)).map(([key, name]) => {
        const values = key === "k" ? kinds : opts[key];
        return `<label class="rs-ctl"><span>${esc(name)}</span><select data-dim="${key}"${values.length < 2 ? " disabled" : ""}>${optionsHtml(values, key, norm(sel[key]))}</select></label>`;
      }).join("");
      // Which updates drew this combination: newest is the default, earlier ones stay one choice away.
      const drawnIn = updatesWith(figs.filter((f) => same(f, sel)));
      // Updates that have this combination at all (drawn, failed or missing): each one stays reachable.
      const reach = [...new Set([...drawnIn, ...entriesOf({ ...sel, u: "" }).map((r) => r._u)])];
      if (sel.u && !reach.includes(sel.u)) sel.u = "";
      const updateControl = topicMode && (reach.length > 1 || sel.u)
        ? `<label class="rs-ctl"><span>Update</span><select data-dim="u"><option value=""${sel.u ? "" : " selected"}>Newest with a figure (${esc(updTitle(drawnIn[0] ?? reach[0] ?? ""))})</option>${scope.readable.filter((u) => reach.includes(u.id)).map((u) => `<option value="${esc(u.id)}"${u.id === sel.u ? " selected" : ""}>${esc(u.data.title)}${drawnIn.includes(u.id) ? "" : " (no figure)"}</option>`).join("")}</select></label>` : "";
      const axes = ["temperature", "sample", "update"].filter((a) => axisValues(a, opts).length >= 2);
      if (sel.cmp && !axes.includes(sel.cmp)) sel.cmp = "";
      let compare = "";
      let panels;
      const a = findFigure(figs, sel);
      if (sel.cmp) {
        const values = axisValues(sel.cmp, opts);
        const current = sel.cmp === "update" ? (a?._u || sel.u || values[0]) : norm(sel[axisKey[sel.cmp]]);
        if (!values.includes(sel.cv) || sel.cv === current) sel.cv = values.find((v) => v !== current) ?? "";
        compare = `<label class="rs-ctl"><span>Against</span><select data-cv>${values.map((v) => `<option value="${esc(v)}"${v === sel.cv ? " selected" : ""}>${esc(axisLabel(sel.cmp, v))}</option>`).join("")}</select></label>`;
        const bSel = sel.cmp === "update" ? { ...sel, u: sel.cv } : { ...sel, [axisKey[sel.cmp]]: sel.cv };
        const bFig = findFigure(sel.cmp === "update" ? allFigs : figs, bSel);
        const skippedSamples = sel.cmp === "sample" ? opts.s.filter((v) => v !== "" && v !== current && !comparableSample(v)).length : 0;
        panels = `${skippedSamples ? `<p class="rs-note" data-align="skipped">${skippedSamples} Sample${skippedSamples === 1 ? " is" : "s are"} not offered: different or unrecorded substrate.</p>` : ""}${alignNote(a, bFig, sel.cmp)}<div class="rs-compare">${panel("A", axisLabel(sel.cmp, current), a, sel.cmp === "update" ? { ...sel, u: current } : sel)}${panel("B", axisLabel(sel.cmp, sel.cv), bFig, bSel)}</div>`;
      } else {
        panels = panel("A", "", a, sel);
      }
      const compareSwitch = axes.length
        ? `<label class="rs-ctl"><span>Compare</span><select data-cmp><option value="">Off</option>${axes.map((x) => `<option value="${x}"${x === sel.cmp ? " selected" : ""}>${esc({ temperature: "Two temperatures", sample: "Two Samples", update: "Two updates" }[x])}</option>`).join("")}</select></label>${compare}`
        : "";
      const focus = viewer.contains(document.activeElement) ? document.activeElement.getAttribute("data-dim") || (document.activeElement.hasAttribute("data-cmp") ? "cmp" : document.activeElement.hasAttribute("data-cv") ? "cv" : null) : null;
      viewer.innerHTML = `<div class="rs-controls">${controls}${updateControl}${compareSwitch}</div>${panels}`;
      if (focus) viewer.querySelector(focus === "cmp" ? "[data-cmp]" : focus === "cv" ? "[data-cv]" : `[data-dim="${focus}"]`)?.focus({ preventScroll: true });
      renderZoom(a, opts);
    }

    function renderZoom() {
      if (!sel.z) { zoom.hidden = true; zoom.innerHTML = ""; document.body.classList.remove("rs-noscroll"); return; }
      const img = viewer?.querySelector(`[data-zoom="${sel.z}"] img`);
      if (!img) { zoom.hidden = true; return; }
      zoom.hidden = false;
      document.body.classList.add("rs-noscroll");
      zoom.innerHTML = `<div class="rs-zoom-bar"><span>${esc(img.alt)}</span><span class="rs-zoom-btns"><button type="button" class="rs-btn" data-level="1">Fit</button><button type="button" class="rs-btn" data-level="2">200%</button><button type="button" class="rs-btn" data-level="3">300%</button><button type="button" class="rs-btn" data-close>Close</button></span></div>
        <div class="rs-zoom-body"><img src="${esc(img.getAttribute("src"))}" alt="${esc(img.alt)}" class="rs-zoom-img" style="width:100%" /></div>`;
      zoom.querySelector("[data-close]").focus({ preventScroll: true });
    }

    function write(patch, push = true) {
      Object.assign(sel, patch);
      // An empty value ("not applicable") is written as "-" so that it is told apart from "not chosen".
      const enc = (v) => (norm(v) === "" ? "-" : v);
      R.setParams({ k: sel.k, s: enc(sel.s), t: enc(sel.t), h: enc(sel.h), d: enc(sel.d), v: sel.v, u: sel.u, z: sel.z, cmp: sel.cmp, cv: sel.cv }, { push, state: { zoom: !!sel.z } });
    }
    const select = (dims, u = "") => write({ k: dims.k, s: dims.s, t: dims.t, h: dims.h, d: dims.d, v: dims.v, u: topicMode ? u : "" });

    host.addEventListener("change", (event) => {
      const t = event.target;
      if (t.matches("[data-dim]")) {
        const key = t.dataset.dim;
        if (key === "k") {
          // Another plot: keep as much of the current selection as the new plot has.
          const score = (f) => DIMS.reduce((n, [d]) => n + (dimsOf(f)[d] === norm(sel[d]) ? 1 : 0), 0);
          const best = figs.filter((f) => f.kind === t.value).sort((x, y) => score(y) - score(x) || rank(x) - rank(y))[0];
          if (best) select(dimsOf(best));
        } else write({ [key]: t.value });
        if (sel.cmp === "update") { /* axis value stays */ }
        renderViewer();
      } else if (t.matches("[data-cmp]")) { write({ cmp: t.value, cv: "" }); renderViewer(); }
      else if (t.matches("[data-cv]")) { write({ cv: t.value }); renderViewer(); }
      else if (t.id === "rs-cov-filter" || t.id === "rs-cov-sample") renderCoverage();
    });
    host.addEventListener("click", (event) => {
      const chipLink = event.target.closest("[data-fig]");
      if (chipLink) {
        event.preventDefault();
        const f = figs.find((x) => `${x._u}/${x.id}` === chipLink.dataset.fig);
        if (f) { write({ cmp: "", cv: "", z: "" }); select(dimsOf(f), f._u); renderViewer(); viewer?.scrollIntoView({ block: "start" }); R.saveScroll(); }
        return;
      }
      const open = event.target.closest("[data-zoom]");
      if (open) { write({ z: open.dataset.zoom }); renderViewer(); return; }
      const view = event.target.closest("[data-view]");
      if (view) { write({ v: view.dataset.view, ...(view.dataset.u ? { u: view.dataset.u } : {}) }); renderViewer(); return; }
      const level = event.target.closest("[data-level]");
      if (level) { zoom.querySelector(".rs-zoom-img").style.width = `${Number(level.dataset.level) * 100}%`; return; }
      if (event.target.closest("[data-close]")) closeZoom();
    });
    function closeZoom() {
      if (history.state?.zoom) history.back();
      else { write({ z: "" }, false); renderViewer(); }
    }
    document.addEventListener("keydown", (event) => { if (event.key === "Escape" && sel.z && host.isConnected) closeZoom(); });
    // A broken image says so instead of leaving a blank box.
    host.addEventListener("error", (event) => {
      const img = event.target;
      if (img.tagName !== "IMG") return;
      const note = document.createElement("p");
      note.className = "rs-error";
      note.setAttribute("role", "alert");
      note.textContent = `The image could not be loaded (${img.getAttribute("src")}).`;
      img.replaceWith(note);
    }, true);
    // Back / Forward inside the same page: re-read the address, keep the page where it is.
    window.addEventListener("research:selection", () => { if (!host.isConnected) return; sel = readSelection(); renderViewer(); });

    renderCoverage();
    renderViewer();
  };
})();
