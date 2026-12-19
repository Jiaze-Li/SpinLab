// Research topic pages: all figures of one update.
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
  const dimsOf = (f) => ({ k: f.kind, s: norm(f.sampleUID), t: norm(f.temperatureK), h: norm(f.harmonic), d: norm(f.device), v: f.view });
  const same = (f, sel) => DIMS.every(([key]) => dimsOf(f)[key] === norm(sel[key]));
  const numeric = (a, b) => Number(a) - Number(b) || String(a).localeCompare(String(b));

  R.mountFigures = (host, ctx, update) => {
    const figs = update.data.figures || [];
    const coverage = update.data.coverage || [];
    const base = `./research/${ctx.topicId}/updates/${update.id}/`;
    const sampleName = (uid) => (update.data.samples || []).find((s) => s.uid === uid)?.name || uid;
    const label = {
      k: (v) => R.FIGURE_KIND[v] || v,
      s: (v) => (v === "" ? "All Samples" : sampleName(v)),
      t: (v) => (v === "" ? "Any temperature" : `${v} K`),
      h: (v) => (v === "" ? "Any harmonic" : `${v}ω`),
      d: (v) => (v === "" ? "Any device" : v),
      v: (v) => R.VIEW[v] || v,
    };

    if (!figs.length && !coverage.length) {
      host.innerHTML = `<p class="rs-empty">This update has no figures${update.data.kind === "correction" ? ": it corrects earlier text and draws nothing new" : ""}.</p>`;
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
        if (key === "d") rows.forEach((r) => values.add(norm(r.device)));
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
    const first = ordered[0];

    let sel = readSelection();
    function readSelection() {
      const p = R.params();
      const start = first ? dimsOf(first) : { k: "", s: "", t: "", h: "", d: "", v: "processed" };
      const out = { ...start };
      for (const [key] of DIMS) if (p.has(key)) out[key] = p.get(key) === "-" ? "" : p.get(key);
      out.z = p.get("z") || "";
      out.cmp = p.get("cmp") || "";
      out.cv = p.get("cv") || "";
      return out;
    }

    const optionsHtml = (values, key, current) =>
      values.map((v) => `<option value="${esc(v)}"${v === current ? " selected" : ""}>${esc(label[key](v))}</option>`).join("");

    // ---- skeleton: written once, so switching never moves the page --------------------------------
    const drawn = coverage.filter((c) => c.state === "drawn").length;
    host.innerHTML = `
      <p class="rs-figcount">${figs.length} figure${figs.length === 1 ? "" : "s"}${coverage.length ? ` · ${coverage.length} combinations: ${drawn} drawn, ${coverage.length - drawn} not drawn` : ""}</p>
      ${figs.length ? `<div id="rs-viewer" class="rs-viewer" aria-live="polite"></div>` : ""}
      ${coverage.length ? `<h3 class="rs-sub" id="coverage">Every combination</h3>
        <label class="rs-filter">Show <select id="rs-cov-filter"><option value="all">All combinations</option><option value="fig">With figures</option><option value="nofig">Without figures</option></select></label>
        <div id="rs-coverage"></div>` : ""}
      <div id="rs-zoom" class="rs-zoom" hidden></div>`;
    const viewer = host.querySelector("#rs-viewer");
    const zoom = host.querySelector("#rs-zoom");

    // ---- coverage table ---------------------------------------------------------------------------
    const covFigs = (row) => (row.figures || []).map((id) => figs.find((f) => f.id === id)).filter(Boolean);
    function renderCoverage() {
      const box = host.querySelector("#rs-coverage");
      if (!box) return;
      const filter = host.querySelector("#rs-cov-filter").value;
      const rows = coverage.filter((r) => filter === "all" || (filter === "fig") === (covFigs(r).length > 0));
      rows.sort((a, b) => Number(covFigs(b).some((f) => f.featured)) - Number(covFigs(a).some((f) => f.featured)));
      if (!rows.length) { box.innerHTML = `<p class="rs-empty">No combination matches.</p>`; return; }
      box.innerHTML = `<table class="rs-table"><thead><tr><th>Sample</th><th>T</th><th>Harmonic</th><th>Device</th><th>Result</th><th>Figures</th></tr></thead><tbody>${rows.map((r) => {
        const fs = covFigs(r);
        const chips = fs.map((f) => `<a class="rs-viewchip" data-fig="${esc(f.id)}" href="${esc(R.figureHref(ctx.topicId, update.id, f))}">${esc(R.VIEW[f.view] || f.view)}</a>`).join(" ");
        return `<tr class="rs-cov-${esc(r.state)}"><td data-label="Sample">${esc(sampleName(r.sampleUID))}</td><td data-label="T">${esc(R.num(r.temperatureK, "K"))}</td>
          <td data-label="Harmonic">${esc(r.harmonic ?? "?")}ω</td><td data-label="Device">${esc(r.device ?? "?")} vs ${esc(r.referenceDevice ?? "?")}</td>
          <td data-label="Result">${R.chip(r.state === "drawn" ? "supported" : r.state === "fitFailure" || r.state === "notComparable" || r.state === "ambiguous" ? "uncertain" : "conflicting", R.COVERAGE[r.state] || r.state)}${r.reason ? `<div class="rs-reason">${esc(r.reason)}</div>` : ""}</td>
          <td data-label="Figures">${chips || `<span class="rs-muted">none</span>`}</td></tr>`;
      }).join("")}</tbody></table>`;
    }

    // ---- viewer -----------------------------------------------------------------------------------
    const findFigure = (figList, s) => figList.find((f) => same(f, s));
    const comboRow = (s) => coverage.find((r) => norm(r.sampleUID) === s.s && norm(r.temperatureK) === s.t && norm(r.harmonic) === s.h && norm(r.device) === s.d);

    function axisValues(axis, opts) {
      if (axis === "temperature") return opts.t.filter((v) => v !== "");
      if (axis === "sample") return opts.s.filter((v) => v !== "");
      if (axis === "update") return ctx.updates.filter((u) => u.data && (u.data.figures || []).length).map((u) => u.id);
      return [];
    }
    const axisKey = { temperature: "t", sample: "s" };
    const axisLabel = (axis, v) => (axis === "update"
      ? `${ctx.updates.find((u) => u.id === v)?.data?.title || v}`
      : label[axisKey[axis]](v));

    function panel(tag, title, figure, figUpdateId, selection) {
      if (!figure) return `<div class="rs-panel">${title ? `<div class="rs-panel-title">${tag} · ${esc(title)}</div>` : ""}${noFigure(selection)}</div>`;
      const ok = R.safeRel(figure.image);
      const src = `./research/${ctx.topicId}/updates/${figUpdateId}/${figure.image}`;
      const cond = figure.conditions || {};
      const dataLink = R.safeRel(figure.data) ? `<a href="./research/${esc(ctx.topicId)}/updates/${esc(figUpdateId)}/${esc(figure.data)}" target="_blank" rel="noopener">Curve values</a>` : "";
      return `<figure class="rs-panel rs-fig">
        ${title ? `<div class="rs-panel-title">${tag} · ${esc(title)}</div>` : ""}
        ${ok ? `<button type="button" class="rs-fig-open" data-zoom="${tag}" aria-label="Zoom: ${esc(figure.caption)}"><img src="${esc(src)}" alt="${esc(figure.caption)}" ${figure.width ? `width="${esc(figure.width)}" height="${esc(figure.height)}"` : ""} /></button>`
          : `<p class="rs-error" role="alert">The image path of this figure is not valid.</p>`}
        <figcaption><strong>${esc(figure.caption)}</strong>
          <div class="rs-evidence-line">${esc(R.VIEW[figure.view] || figure.view)} · ${esc(cond.method ?? "method ?")} · ${esc(R.num(cond.currentRmsA, "A rms"))} at ${esc(R.num(cond.frequencyHz, "Hz"))} · ${esc(figure.repeats ?? "?")} repeat${figure.repeats === 1 ? "" : "s"} · unit ${esc(figure.unit ?? "?")}</div>
          <div class="rs-evidence-line">Datasets ${(figure.datasets || []).map((d) => {
            const m = R.datasetMark(ctx.status, d);
            return `<span class="rs-dataset${m ? ` rs-dataset-${m.kind}` : ""}">${esc(d.id)} r${esc(d.revision)}${m ? ` · ${esc(m.text)}` : ""}</span>`;
          }).join(" ") || "none (summary of several Samples)"}</div>
          ${dataLink ? `<div class="rs-evidence-line">${dataLink}</div>` : ""}</figcaption></figure>`;
    }

    function noFigure(selection) {
      const row = selection.k === "loopOverlay" ? comboRow(selection) : null;
      const others = figs.filter((f) => f.kind === selection.k && DIMS.every(([key]) => key === "v" || dimsOf(f)[key] === norm(selection[key])));
      const switchTo = others.map((f) => `<button type="button" class="rs-btn" data-view="${esc(f.view)}">Show ${esc((R.VIEW[f.view] || f.view).toLowerCase())}</button>`).join(" ");
      const why = row
        ? `${R.chip("conflicting", R.COVERAGE[row.state] || row.state)} ${esc(row.reason || (row.state === "drawn" ? `No ${selection.v} figure was drawn for this combination.` : ""))}`
        : "No figure was drawn for this combination, and the update lists no reason.";
      return `<div class="rs-nofig"><p>${why}</p>${switchTo ? `<p>${switchTo}</p>` : ""}</div>`;
    }

    function renderViewer() {
      if (!viewer) return;
      const opts = optionsFor(sel.k);
      const hidden = (key) => opts[key].length < 2 && (opts[key][0] ?? "") === "";
      const controls = DIMS.filter(([key]) => key === "k" ? kinds.length > 1 : !hidden(key)).map(([key, name]) => {
        const values = key === "k" ? kinds : opts[key];
        return `<label class="rs-ctl"><span>${esc(name)}</span><select data-dim="${key}"${values.length < 2 ? " disabled" : ""}>${optionsHtml(values, key, norm(sel[key]))}</select></label>`;
      }).join("");
      const axes = ["temperature", "sample", "update"].filter((a) => axisValues(a, opts).length >= 2);
      if (sel.cmp && !axes.includes(sel.cmp)) sel.cmp = "";
      let compare = "";
      let panels;
      const a = findFigure(figs, sel);
      if (sel.cmp) {
        const values = axisValues(sel.cmp, opts);
        const current = sel.cmp === "update" ? update.id : norm(sel[axisKey[sel.cmp]]);
        if (!values.includes(sel.cv) || sel.cv === current) sel.cv = values.find((v) => v !== current) ?? "";
        compare = `<label class="rs-ctl"><span>Against</span><select data-cv>${values.map((v) => `<option value="${esc(v)}"${v === sel.cv ? " selected" : ""}>${esc(axisLabel(sel.cmp, v))}</option>`).join("")}</select></label>`;
        let bFig, bUpdateId = update.id, bSel = sel;
        if (sel.cmp === "update") {
          bUpdateId = sel.cv;
          bFig = findFigure(ctx.updates.find((u) => u.id === sel.cv)?.data?.figures || [], sel);
        } else {
          bSel = { ...sel, [axisKey[sel.cmp]]: sel.cv };
          bFig = findFigure(figs, bSel);
        }
        panels = `<div class="rs-compare">${panel("A", axisLabel(sel.cmp, current), a, update.id, sel)}${panel("B", axisLabel(sel.cmp, sel.cv), bFig, bUpdateId, bSel)}</div>`;
      } else {
        panels = panel("A", "", a, update.id, sel);
      }
      const compareSwitch = axes.length
        ? `<label class="rs-ctl"><span>Compare</span><select data-cmp><option value="">Off</option>${axes.map((x) => `<option value="${x}"${x === sel.cmp ? " selected" : ""}>${esc({ temperature: "Two temperatures", sample: "Two Samples", update: "Two updates" }[x])}</option>`).join("")}</select></label>${compare}`
        : "";
      const focus = viewer.contains(document.activeElement) ? document.activeElement.getAttribute("data-dim") || (document.activeElement.hasAttribute("data-cmp") ? "cmp" : document.activeElement.hasAttribute("data-cv") ? "cv" : null) : null;
      viewer.innerHTML = `<div class="rs-controls">${controls}${compareSwitch}</div>${panels}`;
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
      R.setParams({ k: sel.k, s: enc(sel.s), t: enc(sel.t), h: enc(sel.h), d: enc(sel.d), v: sel.v, z: sel.z, cmp: sel.cmp, cv: sel.cv }, { push, state: { zoom: !!sel.z } });
    }
    const select = (dims) => write({ k: dims.k, s: dims.s, t: dims.t, h: dims.h, d: dims.d, v: dims.v });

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
      else if (t.id === "rs-cov-filter") renderCoverage();
    });
    host.addEventListener("click", (event) => {
      const chipLink = event.target.closest("[data-fig]");
      if (chipLink) {
        event.preventDefault();
        const f = figs.find((x) => x.id === chipLink.dataset.fig);
        if (f) { write({ cmp: "", cv: "", z: "" }); select(dimsOf(f)); renderViewer(); viewer?.scrollIntoView({ block: "start" }); R.saveScroll(); }
        return;
      }
      const open = event.target.closest("[data-zoom]");
      if (open) { write({ z: open.dataset.zoom }); renderViewer(); return; }
      const view = event.target.closest("[data-view]");
      if (view) { write({ v: view.dataset.view }); renderViewer(); return; }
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
