// The recorded data of the page: the files SpinLab published under raw-plots/, and the plots of the open Sample below its
// charts, sorted by test, then temperature, then angle. What only accompanies the signal is folded, with its number.
// The list of a Sample is loaded when it is opened, its pictures when they come into view. Everything shown was
// drawn and sorted by SpinLab; nothing is computed here. Extends the page through registerFeature().
(function () {
  const ROOT = "./raw-plots/";
  const { testsOf } = window.SpinLabOverview;
  const files = new Map();
  const view = { sampleUID: null, test: null, reviewOnly: false };
  let filesStamp = null;
  let shown = [];

  async function readJSON(path) {
    const response = await fetch(`${ROOT}${path}`);
    // A host that answers a missing file with the home page has not published it.
    if (!response.ok || !(response.headers.get("content-type") ?? "").includes("json")) throw new Error(`${path} is not there`);
    return response.json();
  }

  /** Kept until SpinLab publishes again; one that failed is asked for again the next time. */
  function once(path) {
    const stamp = state.report?.exportedAt ?? "";
    if (stamp !== filesStamp) {
      filesStamp = stamp;
      files.clear();
    }
    if (!files.has(path)) {
      const answer = readJSON(path);
      files.set(path, answer);
      answer.catch(() => { if (files.get(path) === answer) files.delete(path); });
    }
    return files.get(path);
  }
  const plotsOf = async (sampleUID) => (await once(`samples/${encodeURIComponent(sampleUID)}.json`)).plots;
  const curvesOf = async (sampleUID) => (await once(`curves/${encodeURIComponent(sampleUID)}.json`)).curves;
  const overview = () => once("overview.json");

  function groupBy(items, key) {
    const groups = new Map();
    items.forEach((item) => {
      const name = key(item);
      if (!groups.has(name)) groups.set(name, []);
      groups.get(name).push(item);
    });
    return [...groups];
  }

  const testKey = (plot) => plot.test ?? "unknown";
  const temperatureName = (plot) => (plot.temperatureK === null ? "No fixed temperature" : `${plot.temperatureK} K`);

  function angleName(plot) {
    const angle = /^(-?[\d.]+)deg$/.exec(plot.device ?? "");
    if (angle) return `${angle[1]}°`;
    return plot.device ? plot.device[0].toUpperCase() + plot.device.slice(1) : "No angle";
  }

  const signalName = (plot) => [plot.harmonic ? `${plot.harmonic}ω` : "", plot.signal ?? "", plot.part ? `part ${plot.part[0]} of ${plot.part[1]}` : ""].filter(Boolean).join(" · ");
  const openPictures = (plots, at) => openLightbox(plots.map((plot) => ({ url: ROOT + plot.image, source_file: plot.file })), at);

  // Asked for by "To review only", a plot is shown whatever its signal.
  const folds = (plot) => Boolean(plot.beside) && !view.reviewOnly;

  function cardHtml(plot) {
    const at = shown.push(plot) - 1;
    const signal = signalName(plot);
    const review = plot.review.length ? `<span class="raw-plot-review">To review: ${escapeHtml(plot.review.join("; "))}</span>` : "";
    return `
      <button type="button" class="raw-plot-card${folds(plot) ? " raw-plot-beside" : ""}" title="${escapeHtml(plot.file ?? "")}" data-raw-plot="${at}">
        <img loading="lazy" src="${escapeHtml(ROOT + plot.image)}" alt="${escapeHtml(`${angleName(plot)}, ${temperatureName(plot)}, ${signal}`)}" />
        <span class="raw-plot-signal">${escapeHtml(signal)}</span>${review}
      </button>`;
  }

  /** The rest of a temperature: how many plots are folded and of which signals. */
  function foldHtml(items) {
    const beside = items.filter(folds);
    if (!beside.length) return "";
    const signals = [...new Set(beside.map((plot) => signalName({ ...plot, part: null })))].join(", ");
    return `<button type="button" class="raw-plot-more" data-raw-more aria-expanded="false" data-more="Show ${beside.length} more: ${escapeHtml(signals)}" data-less="Show the main signal only"></button>`;
  }

  function sectionHtml(plots) {
    shown = [];
    const groups = Object.fromEntries(groupBy(plots, testKey));
    const tests = testsOf({ tests: Object.fromEntries(Object.entries(groups).map(([key, items]) => [key, items.length])) });
    if (!groups[view.test]) view.test = tests[0].key;
    const toReview = groups[view.test].filter((plot) => plot.review.length);
    const visible = view.reviewOnly ? toReview : groups[view.test];
    const temperatures = groupBy(visible, temperatureName);
    const { name: testName, sweep: testSweep } = tests.find(({ key }) => key === view.test);
    return `
      <div class="section-title">Recorded data <span class="muted">${plots.length} plots</span></div>
      <div class="raw-plot-bar">
        ${tests.map(({ key, name, sweep, files: count }) => `
          <button type="button" class="raw-plot-test" data-raw-test="${escapeHtml(key)}" title="${escapeHtml(sweep)}" aria-pressed="${key === view.test}">${escapeHtml(name)} <span>${count}</span></button>`).join("")}
        ${toReview.length ? `<label><input type="checkbox" data-raw-review ${view.reviewOnly ? "checked" : ""} /> To review only (${toReview.length})</label>` : ""}
      </div>
      ${temperatures.length ? "" : `<div class="muted">Nothing to review here.</div>`}
      ${temperatures.map(([temperature, items], at) => `
        <details class="raw-plot-temperature" ${at === 0 ? "open" : ""}>
          <summary><b title="${escapeHtml(testSweep)}">${escapeHtml(testName)}</b> · ${escapeHtml(temperature)} <span class="muted">${items.length} plot${items.length === 1 ? "" : "s"} · ${escapeHtml(groupBy(items, angleName).map(([angle]) => angle).join(", "))}</span></summary>
          ${foldHtml(items)}
          <div class="raw-plot-angles">${groupBy(items, angleName).map(([angle, cards]) => `
            <section><h3>${escapeHtml(angle)}</h3>
            <div class="raw-plot-cards">${cards.map(cardHtml).join("")}</div></section>`).join("")}</div>
        </details>`).join("")}`;
  }

  async function fill(sample) {
    const box = document.createElement("section");
    box.className = "raw-plots";
    box.setAttribute("aria-label", "recorded data");
    box.innerHTML = `<div class="section-title">Recorded data</div><div class="muted">Loading…</div>`;
    els.chartsBody.append(box);
    if (view.sampleUID !== sample.sampleUID) Object.assign(view, { sampleUID: sample.sampleUID, test: null, reviewOnly: false });
    let plots = null;
    try {
      plots = await plotsOf(sample.sampleUID);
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
      const test = event.target.closest("[data-raw-test]");
      if (test) {
        Object.assign(view, { test: test.dataset.rawTest, reviewOnly: false });
        draw();
        return;
      }
      const more = event.target.closest("[data-raw-more]");
      if (more) {
        more.setAttribute("aria-expanded", String(more.getAttribute("aria-expanded") !== "true"));
        return;
      }
      const card = event.target.closest("[data-raw-plot]");
      if (!card) return;
      // Going through the pictures passes over the folded ones.
      const open = [...box.querySelectorAll("[data-raw-plot]")].filter((item) => !item.matches('[aria-expanded="false"] ~ * .raw-plot-beside'));
      openPictures(open.map((item) => shown[Number(item.dataset.rawPlot)]), open.indexOf(card));
    });
  }

  /** The test the recorded data of this Sample opens with. */
  const choose = (sampleUID, test) => Object.assign(view, { sampleUID, test, reviewOnly: false });

  window.SpinLabRawPlots = { ROOT, plotsOf, curvesOf, overview, angleName, temperatureName, signalName, openPictures, choose };

  registerFeature({
    renderChartsPanel(base) {
      base();
      const sample = selectedSample();
      if (sample?.sampleUID && sample.rawPlotCount) void fill(sample);
    },
  });
})();
