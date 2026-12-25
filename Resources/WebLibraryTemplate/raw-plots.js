// The raw-value plots of the open Sample, below its charts: method, then temperature, then angle.
// The list of a Sample is loaded when it is opened, its pictures when they come into view. Everything shown was
// drawn and sorted by SpinLab; nothing is computed here. Extends the page through registerFeature().
(function () {
  const ROOT = "./raw-plots/";
  const METHOD_NAMES = { "3w": "3ω", "2w": "2ω", ahe: "AHE", afm: "AFM", rsm: "RSM", unknown: "Type not known" };
  const lists = new Map();
  const view = { sampleUID: null, method: null, reviewOnly: false };
  let listsStamp = null;
  let shown = [];

  async function readJSON(path) {
    const response = await fetch(`${ROOT}${path}`);
    // A host that answers a missing file with the home page has not published it.
    if (!response.ok || !(response.headers.get("content-type") ?? "").includes("json")) return null;
    return response.json();
  }

  async function load(sampleUID) {
    const stamp = state.report?.exportedAt ?? "";
    if (stamp !== listsStamp) {
      listsStamp = stamp;
      lists.clear();
    }
    if (!lists.has(sampleUID)) lists.set(sampleUID, (await readJSON(`samples/${encodeURIComponent(sampleUID)}.json`))?.plots ?? null);
    return lists.get(sampleUID);
  }

  function groupBy(items, key) {
    const groups = new Map();
    items.forEach((item) => {
      const name = key(item);
      if (!groups.has(name)) groups.set(name, []);
      groups.get(name).push(item);
    });
    return [...groups];
  }

  const methodName = (method) => METHOD_NAMES[method] ?? method;
  const temperatureName = (plot) => (plot.temperatureK === null ? "No fixed temperature" : `${plot.temperatureK} K`);

  function angleName(plot) {
    const angle = /^(-?[\d.]+)deg$/.exec(plot.device ?? "");
    if (angle) return `${angle[1]}°`;
    return plot.device ? plot.device[0].toUpperCase() + plot.device.slice(1) : "No angle";
  }

  function cardHtml(plot) {
    const at = shown.push(plot) - 1;
    const signal = [plot.harmonic ? `${plot.harmonic}ω` : "", plot.signal ?? "", plot.part ? `part ${plot.part[0]} of ${plot.part[1]}` : ""].filter(Boolean).join(" · ");
    const review = plot.review.length ? `<span class="raw-plot-review">To review: ${escapeHtml(plot.review.join("; "))}</span>` : "";
    return `
      <button type="button" class="chart-card raw-plot-card" title="${escapeHtml(plot.file ?? "")}" data-raw-plot="${at}">
        <img loading="lazy" src="${escapeHtml(ROOT + plot.image)}" alt="${escapeHtml(`${angleName(plot)}, ${temperatureName(plot)}, ${signal}`)}" />
        <span class="raw-plot-signal">${escapeHtml(signal)}</span>${review}
      </button>`;
  }

  function sectionHtml(plots) {
    shown = [];
    const methods = groupBy(plots, (plot) => plot.method);
    if (!methods.some(([method]) => method === view.method)) view.method = methods[0][0];
    const inMethod = methods.find(([method]) => method === view.method)[1];
    const toReview = inMethod.filter((plot) => plot.review.length);
    const visible = view.reviewOnly ? toReview : inMethod;
    const temperatures = groupBy(visible, temperatureName);
    return `
      <div class="section-title">Recorded data <span class="muted">${plots.length} plots</span></div>
      <div class="raw-plot-bar">
        ${methods.map(([method, items]) => `
          <button type="button" class="raw-plot-method" data-raw-method="${escapeHtml(method)}" aria-pressed="${method === view.method}">${escapeHtml(methodName(method))} <span>${items.length}</span></button>`).join("")}
        ${toReview.length ? `<label><input type="checkbox" data-raw-review ${view.reviewOnly ? "checked" : ""} /> To review only (${toReview.length})</label>` : ""}
      </div>
      ${temperatures.length ? "" : `<div class="muted">Nothing to review here.</div>`}
      ${temperatures.map(([temperature, items], at) => `
        <details class="raw-plot-temperature" ${at === 0 ? "open" : ""}>
          <summary>${escapeHtml(temperature)} <span class="muted">${escapeHtml(groupBy(items, angleName).map(([angle]) => angle).join(", "))}</span></summary>
          ${groupBy(items, angleName).map(([angle, cards]) => `
            <h3>${escapeHtml(angle)}</h3>
            <div class="chart-gallery">${cards.map(cardHtml).join("")}</div>`).join("")}
        </details>`).join("")}`;
  }

  async function fill(sample) {
    const box = document.createElement("section");
    box.className = "raw-plots";
    box.setAttribute("aria-label", "recorded data");
    box.innerHTML = `<div class="section-title">Recorded data</div><div class="muted">Loading…</div>`;
    els.chartsBody.append(box);
    if (view.sampleUID !== sample.sampleUID) Object.assign(view, { sampleUID: sample.sampleUID, method: null, reviewOnly: false });
    let plots = null;
    try {
      plots = await load(sample.sampleUID);
    } catch {
      plots = null;
    }
    // Another Sample may have been opened, or the panel drawn again, while the list was loading.
    if (!box.isConnected) return;
    if (!plots?.length) {
      box.innerHTML = `<div class="section-title">Recorded data</div><div class="muted">The recorded-data plots could not be loaded.</div>`;
      return;
    }
    const draw = () => { box.innerHTML = sectionHtml(plots); };
    draw();
    box.addEventListener("change", (event) => {
      if (!event.target.matches("[data-raw-review]")) return;
      view.reviewOnly = event.target.checked;
      draw();
    });
    box.addEventListener("click", (event) => {
      const method = event.target.closest("[data-raw-method]");
      if (method) {
        Object.assign(view, { method: method.dataset.rawMethod, reviewOnly: false });
        draw();
        return;
      }
      const card = event.target.closest("[data-raw-plot]");
      if (card) openLightbox(shown.map((plot) => ({ url: ROOT + plot.image, source_file: plot.file })), Number(card.dataset.rawPlot));
    });
  }

  registerFeature({
    renderChartsPanel(base) {
      base();
      const sample = selectedSample();
      if (sample?.sampleUID && sample.rawPlotCount) void fill(sample);
    },
  });
})();
