// The sample list of the Library: one card per Sample, seen by sample or by test, opened in place with everything the
// Library has of it. The boxes of all plots exist from the start, so nothing moves while scrolling; only those near the
// screen are drawn or loaded. What belongs where is decided in overview-model.js. Extends the page through
// registerFeature() and is the last to do so, because it moves the panels the others fill.
(function () {
  const { build, blockAt, order, petals, testOf, testsOf, onePerFile } = window.SpinLabOverview;
  const draw = window.SpinLabOverviewDraw, stars = window.SpinLabOverviewStars, recorded = window.SpinLabRawPlots;
  const KEPT = "spinlab.library", SEEN = "spinlab.library.seen", STRIP = 3;
  const list = byId("ov-list"), workspace = document.querySelector(".workspace");
  const SORTS = {
    difference: ["Strongest angle dependence first", "1ω alike at every angle but 2ω or 3ω not: first. Weak or unchecked signals: lower. Changes only the order, not the plots."],
    name: ["Sample name", "Changes only the order, not the plots."],
    newest: ["Newest data first", "By the date of the last measurement. Changes only the order, not the plots."],
  };

  const read = (key) => { try { return JSON.parse(localStorage.getItem(key)); } catch { return null; } };
  const keep = (key, value) => { try { localStorage.setItem(key, JSON.stringify(value)); } catch { /* a private window keeps nothing */ } };
  const choice = { view: "sample", test: "AHE", sort: "difference", temperature: "", infer: false, stack: false, starred: false, ...read(KEPT) };
  let seen = read(SEEN);
  let samples = [], cards = new Map(), drawn = new WeakMap(), published = null, openKey = null;
  let openState = { details: false, raw: false, blockKey: "", deviceKey: "" };
  const CF = () => window.SpinLabCombinedFigures ?? null;
  const choose = (change) => { Object.assign(choice, change); keep(KEPT, choice); };
  const comparing = () => state.compare.mode === "compare";

  // MARK: one card

  function petalNote(harmonic) {
    if (!harmonic.hasPetals) return harmonic.directions ? `${harmonic.directions} direction${harmonic.directions === 1 ? "" : "s"} only` : "ΔR not available";
    return [`max ${draw.quantity(harmonic.largest, harmonic.unit)}`, harmonic.stray.length ? `${harmonic.stray.map((angle) => `${angle}°`).join(", ")} left out: a reading jumps` : "",
      harmonic.oppositeDiffers ? "opposite directions differ" : "", harmonic.onlySixty ? "60° steps only: a 60° repeat cannot show yet" : ""].filter(Boolean).join("<br>");
  }

  /** Says which of the shown loops have something a person has not confirmed yet. */
  function reviewHtml(harmonic) {
    const open = harmonic.angles.filter(({ loops: [loop] }) => loop.review.length);
    if (!open.length) return "";
    const which = open.length > 2 ? `${open.length} angles` : open.map(({ angle }) => `${angle}°`).join(", ");
    return ` <b class="ov-review" title="${escapeHtml([...new Set(open.flatMap(({ loops: [loop] }) => loop.review))].join("; "))}">${which} to review</b>`;
  }

  function blockHtml(sample, block, opened) {
    const panel = (number, inside) => `<div class="ov-panel" data-harmonic="${number}">${inside}</div>`;
    const others = opened ? [] : sample.blocks.filter((other) => other !== block && other.temperatureK === block.temperatureK);
    const { name, sweep } = testOf("AHE");
    return `<section class="ov-block${opened && choice.stack ? " ov-stacked" : ""}" data-temperature="${block.temperatureK}" data-current="${block.currentMA}">
      <h3>${name} <span>${sweep}</span> ${draw.conditions(block)}${others.length ? ` <span>also ${others.map((other) => draw.current(other.currentMA)).join(", ")}</span>` : ""}
        ${block.standsOut ? `<b class="ov-tag ov-stands-out">1ω alike, higher harmonics differ</b>` : ""}${block.noControl ? `<b class="ov-tag">No 1ω comparison</b>` : ""}</h3>
      <div class="ov-loops">${[1, 2, 3].map((number) => panel(number, `<h4>${number}ω <span>${draw.SIGNAL[number]}</span>${block.harmonics[number] ? reviewHtml(block.harmonics[number]) : ""}</h4>${block.harmonics[number]
        ? `<button type="button" class="ov-enlarge" aria-label="Enlarge ${number}ω at ${draw.conditions(block)}">⤢</button><div class="ov-box"></div><p class="ov-scale">&nbsp;</p>`
        : `<div class="ov-box ov-none">not measured</div><p class="ov-scale">&nbsp;</p>`}`)).join("")}</div>
      ${Object.values(block.harmonics).some((harmonic) => harmonic.hasPetals) ? `<div class="ov-petals">${[1, 2, 3].map((number) => panel(number, block.harmonics[number]
        ? `${block.harmonics[number].hasPetals ? `<div class="ov-dial"></div>` : ""}<p>${petalNote(block.harmonics[number])}</p>` : "")).join("")}</div>${draw.legend(choice.infer)}` : ""}
    </section>`;
  }

  function stripHtml({ key, name, sweep, files }) {
    const boxes = Math.min(STRIP, files);
    return `<section class="ov-strip" data-test="${escapeHtml(key)}"><h3>${escapeHtml(name)} <span>${escapeHtml(sweep)}${files > boxes ? ` · ${boxes} of ${files} files` : ""}</span></h3>
      <div class="ov-pictures-row">${`<button type="button" class="ov-picture"><i></i><span>&nbsp;</span></button>`.repeat(boxes)}</div></section>`;
  }

  const shownBlock = (sample) => (choice.temperature === "" ? sample.main : blockAt(sample, Number(choice.temperature)));

  /** What a closed card shows: the chosen test, or else the first one the Sample has. */
  function bodyHtml(sample, opened) {
    const tests = testsOf(sample), test = choice.view === "test" ? tests.find(({ key }) => key === choice.test) : tests[0];
    if (opened) return { blocks: sample.blocks, html: `<div class="ov-blocks">${sample.blocks.map((block) => blockHtml(sample, block, true)).join("")}</div>` };
    if (!test) return { blocks: [], html: `<p class="ov-missing">No recorded data</p>` };
    if (test.key !== "AHE" || !sample.blocks.length) return { blocks: [], html: stripHtml(test) };
    const block = shownBlock(sample);
    return block ? { blocks: [block], html: blockHtml(sample, block, false) } : { blocks: [], html: `<p class="ov-missing">AHE was not measured at ${escapeHtml(choice.temperature)} K.</p>` };
  }

  const reasonsHtml = (items) => items.map(({ loop, reasons }) => `<li>${escapeHtml(loop.file)}: ${escapeHtml(reasons.join(", "))}</li>`).join("");

  const growthLine = (sample) => {
    const raw = state.library?.samples?.find((s) => s.id === sample.id);
    if (!raw) return "";
    const m = raw.metadata ?? {};
    const parts = [raw.batchId, m.substrate || raw.substrateTokens?.join(" "), m.oxygen ? `${m.oxygen} mT` : "", m.energy ? `${m.energy} mJ` : "", m.temperature ? `${m.temperature} °C` : ""].filter(Boolean);
    return parts.join(" · ");
  };

  function blockKeyOf(block) { return `${block.temperatureK}|${Number(block.currentMA.toFixed(3))}`; }

  function figCardHtml(id, title, subtitle, testKey, placeholderText) {
    return `<article class="ov-fig-card" data-fig-id="${escapeHtml(id)}" data-drill-test="${escapeHtml(testKey)}">
      <div class="ov-fig-card-head"><h4>${escapeHtml(title)}</h4><span>${escapeHtml(subtitle)}</span></div>
      <div class="ov-fig-box" role="button" tabindex="0" aria-label="Open recorded plots for ${escapeHtml(title)}">
        <div class="ov-fig-placeholder">${escapeHtml(placeholderText)}</div>
      </div>
      <p class="ov-fig-caption">&nbsp;</p>
    </article>`;
  }

  function openedBodyHtml(sample) {
    const series = sample.series ?? [];
    const tests = testsOf(sample);
    const hasAngleComp = sample.blocks.some((b) => Object.values(b.harmonics).some((h) => h.angles.length >= 2));
    const lockinDevices = [...new Set(series.filter((e) => e.harmonic && e.device).map((e) => e.device))].sort();
    const bridgeAheDevices = [...new Set(series.filter((e) => e.test === "AHE" && e.component == null && e.device).map((e) => e.device))].sort();
    const tempDevices = [...new Set([...lockinDevices, ...bridgeAheDevices])];
    const hasTempEvol = tempDevices.some((dev) => new Set(series.filter((e) => e.test === "AHE" && e.device === dev && Number.isFinite(e.temperatureK)).map((e) => e.temperatureK)).size >= 2);
    const hasRT = series.some((e) => e.test === "RT");
    const hasMR = series.some((e) => e.test === "MR");
    const hasRot = series.some((e) => e.test === "rotation");
    const hasIV = series.some((e) => e.test === "IV");
    const mapTests = tests.filter((t) => t.key === "AFM" || t.key === "RSM");
    const activeBlock = sample.blocks.find((b) => blockKeyOf(b) === openState.blockKey) ?? sample.main ?? sample.blocks[0];
    const activeDevice = tempDevices.includes(openState.deviceKey) ? openState.deviceKey : (tempDevices[0] ?? "");
    const parts = [];

    if (hasAngleComp && activeBlock) {
      const bOpts = sample.blocks.map((b) => `<option value="${escapeHtml(blockKeyOf(b))}"${b === activeBlock ? " selected" : ""}>${escapeHtml(draw.conditions(b))}</option>`).join("");
      parts.push(`<section class="ov-section ov-angle-sec" data-block-key="${escapeHtml(blockKeyOf(activeBlock))}">
        <div class="ov-section-head"><h3>Angle comparison — 1ω, 2ω, 3ω</h3><div class="ov-section-controls"><label>Condition <select class="ov-angle-block">${bOpts}</select></label></div></div>
        <div class="ov-grid-3">${[1, 2, 3].map((h) => figCardHtml(`ang-${h}`, `${h}ω loops (${draw.SIGNAL[h]})`, "devices overlaid", "AHE", `Loading ${h}ω loops…`)).join("")}</div>
        <div class="ov-ang-dep-wrap">${figCardHtml("ang-dep", "Signed value vs device angle + polar", "3ω / strongest available", "AHE", "Loading angle dependence…")}</div>
      </section>`);
    }

    if (hasTempEvol && activeDevice) {
      const dOpts = tempDevices.map((d) => `<option value="${escapeHtml(d)}"${d === activeDevice ? " selected" : ""}>${escapeHtml(d)}</option>`).join("");
      parts.push(`<section class="ov-section ov-temp-sec" data-device="${escapeHtml(activeDevice)}">
        <div class="ov-section-head"><h3>Temperature evolution — stacked (Gap 0.3)</h3><div class="ov-section-controls"><label>Device <select class="ov-temp-device">${dOpts}</select></label></div></div>
        <div class="ov-temp-main">${figCardHtml("temp-stack", "Loops against temperature", activeDevice, "AHE", "Loading temperature stack…")}</div>
        <div class="ov-temp-vt">${figCardHtml("temp-vt", "Value against temperature", "R_AHE vs T", "AHE", "Loading R_AHE vs T…")}</div>
      </section>`);
    }

    const otherCards = [];
    if (hasRT) otherCards.push(figCardHtml("rt", "R–T overlay", "true values, unshifted", "RT", "Loading R–T…"));
    if (hasMR) otherCards.push(figCardHtml("mr", "MR (%) stacked", "R(0) = mean(up, down)", "MR", "Loading MR…"));
    if (hasRot) otherCards.push(figCardHtml("rot", "XY Rotation", "Rxx above Rxy", "rotation", "Loading rotation…"));
    if (hasIV) otherCards.push(figCardHtml("iv", "I–V with linear fit", "hollow markers + dashed fit", "IV", "Loading I–V…"));
    if (otherCards.length || mapTests.length) {
      parts.push(`<section class="ov-section ov-other-sec">
        <div class="ov-section-head"><h3>Other measured tests</h3><span class="ov-drill-hint">Click any figure to inspect recorded plots</span></div>
        ${otherCards.length ? `<div class="ov-grid-auto">${otherCards.join("")}</div>` : ""}
        ${mapTests.map((t) => stripHtml(t)).join("")}
      </section>`);
    }

    if (!parts.length) {
      // Fallback for samples that only have uncategorised plots or legacy loops.
      parts.push(`<div class="ov-blocks">${sample.blocks.map((block) => blockHtml(sample, block, true)).join("")}</div>${tests.filter((t) => t.key !== "AHE").map((t) => stripHtml(t)).join("")}`);
    }
    return parts.join("");
  }

  async function fillOpenedFigures(card, sample) {
    const cf = CF();
    const curves = await recorded.curvesOf(sample.uid).catch(() => null);
    if (!card.isConnected || card.dataset.open === undefined) return;
    const setFig = (id, res, emptyText) => {
      const el = card.querySelector(`[data-fig-id="${id}"]`);
      if (!el) return;
      if (!cf) {
        el.querySelector(".ov-fig-box").innerHTML = `<div class="ov-fig-placeholder">${escapeHtml(el.querySelector("h4").textContent)} (wireframe — #921 module not loaded)</div>`;
        return;
      }
      if (!curves) {
        el.querySelector(".ov-fig-box").innerHTML = `<div class="ov-fig-placeholder">Curves could not be loaded.</div>`;
        return;
      }
      if (!res || !res.svg) {
        el.hidden = true;
        return;
      }
      el.hidden = false;
      el.querySelector(".ov-fig-box").innerHTML = res.svg;
      el.querySelector(".ov-fig-caption").textContent = res.caption || emptyText || "";
    };

    const series = sample.series ?? [];
    const angSec = card.querySelector(".ov-angle-sec");
    if (angSec) {
      const bKey = angSec.dataset.blockKey;
      const block = sample.blocks.find((b) => blockKeyOf(b) === bKey) ?? sample.main ?? sample.blocks[0];
      if (block) {
        const subset = series.filter((e) => e.harmonic && e.temperatureK === block.temperatureK && e.currentMA != null && Math.abs(e.currentMA - block.currentMA) <= 0.03 * Math.max(Math.abs(e.currentMA), Math.abs(block.currentMA), 1e-12));
        [1, 2, 3].forEach((h) => {
          const hEntries = subset.filter((e) => e.harmonic === h);
          const r = cf ? cf.renderFigure({ type: "harmonicsByAngle", entries: hEntries, curves: curves || {}, options: { size: "full", panelWidth: 300, height: 210 } }) : null;
          if (r && r.svg) r.caption = `${h}ω ${draw.SIGNAL[h]}, overlaid by device.`;
          setFig(`ang-${h}`, r);
        });
        const bestH = [3, 2, 1].find((h) => (block.harmonics[h]?.angles?.length ?? 0) >= 3);
        if (bestH) {
          const pts = block.harmonics[bestH].angles
            .filter(({ loops: [l] }) => l && Number.isFinite(l.deltaR) && !l.stray)
            .map(({ angle, loops: [l] }) => ({ angle, value: l.deltaR }));
          const unit = block.harmonics[bestH].unit ?? "Ω";
          const r = cf ? cf.renderFigure({ type: "angleDependence", points: pts, options: { harmonic: bestH, unit, size: "full" } }) : null;
          setFig("ang-dep", r);
        } else {
          const el = card.querySelector(`[data-fig-id="ang-dep"]`);
          if (el) el.hidden = true;
        }
      }
    }

    const tempSec = card.querySelector(".ov-temp-sec");
    if (tempSec) {
      const dev = tempSec.dataset.device;
      const lockin = series.filter((e) => e.harmonic && e.device === dev && Number.isFinite(e.temperatureK));
      const bridge = series.filter((e) => e.test === "AHE" && e.component == null && e.device === dev && Number.isFinite(e.temperatureK));
      if (lockin.length) {
        const firstCur = lockin[0].currentMA;
        const r = cf ? cf.renderFigure({ type: "harmonicsByTemperature", entries: lockin, curves: curves || {}, options: { device: dev, currentMA: firstCur, size: "full" } }) : null;
        setFig("temp-stack", r);
      } else {
        const r = cf ? cf.renderFigure({ type: "ahe", entries: bridge, curves: curves || {}, options: { size: "full" } }) : null;
        setFig("temp-stack", r);
      }
      const vtPts = (sample.loops ?? [])
        .filter((l) => l.harmonic === 1 && l.device === dev && Number.isFinite(l.temperatureK) && Number.isFinite(l.deltaR) && !l.stray)
        .sort((a, b) => a.temperatureK - b.temperatureK)
        .map((l) => ({ temperatureK: l.temperatureK, value: l.deltaR }));
      if (vtPts.length >= 2) {
        const unit = (sample.loops.find((l) => l.harmonic === 1 && l.device === dev) || {}).unit ?? "Ω";
        setFig("temp-vt", cf ? cf.renderFigure({ type: "valueVsTemperature", points: vtPts, options: { label: `R_AHE (${unit})`, size: "full" } }) : null);
      } else {
        const el = card.querySelector(`[data-fig-id="temp-vt"]`);
        if (el) el.hidden = true;
      }
    }

    setFig("rt", cf ? cf.renderFigure({ type: "rt", entries: series.filter((e) => e.test === "RT"), curves: curves || {}, options: { size: "full" } }) : null);
    setFig("mr", cf ? cf.renderFigure({ type: "mr", entries: series.filter((e) => e.test === "MR"), curves: curves || {}, options: { size: "full" } }) : null);
    setFig("rot", cf ? cf.renderFigure({ type: "rotation", entries: series.filter((e) => e.test === "rotation"), curves: curves || {}, options: { size: "full" } }) : null);
    const ivEntry = series.find((e) => e.test === "IV" && curves && curves[e.id]);
    setFig("iv", cf && ivEntry ? cf.renderFigure({ type: "iv", curve: curves[ivEntry.id], options: { xUnit: "mA", yUnit: "V", size: "full" } }) : null);
  }

  function renderCard(sample) {
    const card = cards.get(sample.uid), opened = card.dataset.open !== undefined, detail = card.querySelector(".ov-detail");
    card.querySelectorAll(".ov-block, .ov-strip").forEach((element) => near.unobserve(element));
    const { blocks, html } = opened ? { blocks: sample.blocks, html: openedBodyHtml(sample) } : bodyHtml(sample, false);
    const harmonics = opened ? [] : blocks.flatMap((block) => Object.values(block.harmonics));
    const tests = testsOf(sample);
    const rawSample = state.library?.samples?.find((s) => s.id === sample.id);
    const noteCount = (rawSample?.notes ? 1 : 0) + (rawSample?.results?.length ?? 0);
    const gLine = opened ? growthLine(sample) : "";
    const tags = tests.length ? `<div class="ov-measured-tests" role="group" aria-label="Recorded data">${tests.map(({ key, name, files }) => `<button type="button" data-test="${escapeHtml(key)}" title="${files} file${files === 1 ? "" : "s"}">${escapeHtml(name)} <span>${files}</span></button>`).join("")}</div>` : "";
    const inside = document.createElement("div");
    inside.innerHTML = `
      <header>${stars.html(sample.uid)}<h2>${escapeHtml(sample.name)}${seen && sample.stamp && sample.stamp !== seen[sample.uid] ? `<b class="ov-tag ov-new">New data</b>` : ""}</h2>
          ${opened || choice.view === "test" ? "" : tags}
        <button type="button" class="ov-toggle" aria-expanded="${opened}">${opened ? "Close" : "Open"}</button></header>
      ${opened && gLine ? `<p class="ov-growth-line">${escapeHtml(gLine)}</p>` : ""}
      ${stars.problemHtml(sample.uid)}
      ${opened ? `<div class="ov-opened-actions">
        <button type="button" class="ov-drawer-notes" aria-expanded="${openState.details}">Growth details &amp; Notes${noteCount ? ` (${noteCount})` : ""}</button>
        <button type="button" class="ov-drawer-raw" aria-expanded="${openState.raw}">Recorded plots</button>
        <button type="button" class="ov-compare">Compare with similar samples</button>
        ${tags}</div>` : ""}
      ${harmonics.length ? draw.keyHtml(harmonics) : ""}
      ${html}
      ${opened && sample.unplaced.length ? `<details class="ov-lost"><summary>${sample.unplaced.length} not placed</summary><ul>${reasonsHtml(sample.unplaced)}</ul></details>` : ""}`;
    card.style.setProperty("--ov-pictures", inside.querySelectorAll(".ov-picture").length || 1);
    // The panels of an open Sample stay where they are: something may be typed in them.
    [...card.children].forEach((child) => { if (child !== detail) child.remove(); });
    if (detail) detail.before(...inside.children);
    else card.append(...inside.children);
    if (opened) {
      syncDetailVisibility(card);
      void fillOpenedFigures(card, sample);
    } else {
      card.querySelectorAll(".ov-block").forEach((element, at) => drawn.set(element, { sample, block: blocks[at], card, opened }));
      card.querySelectorAll(".ov-block").forEach((element) => near.observe(element));
    }
    card.querySelectorAll(".ov-strip").forEach((element) => { drawn.set(element, { sample, test: element.dataset.test }); near.observe(element); });
  }

  function syncDetailVisibility(card) {
    const detail = card?.querySelector(".ov-detail");
    if (!detail) return;
    const meta = detail.querySelector(".metadata-panel");
    const charts = detail.querySelector(".charts-panel");
    if (meta) meta.hidden = !openState.details;
    if (charts) charts.hidden = !openState.raw;
    detail.hidden = !openState.details && !openState.raw;
  }

  // MARK: what is near the screen

  async function fillBlock(element) {
    const { sample, block, card, opened } = drawn.get(element);
    element.querySelectorAll(".ov-dial").forEach((box) => {
      box.innerHTML = draw.dial(petals(block.harmonics[box.closest(".ov-panel").dataset.harmonic], choice.infer));
    });
    const curves = await recorded.curvesOf(sample.uid).catch(() => null);
    // It may have been scrolled away or drawn anew while the curves were loading.
    if (!element.isConnected || element.dataset.near === undefined) return;
    element.querySelectorAll(".ov-box:not(.ov-none)").forEach((box) => {
      if (!curves) { box.innerHTML = `<span class="ov-failed">The curves could not be loaded.</span>`; return; }
      const { svg, note } = draw.loops(block.harmonics[box.closest(".ov-panel").dataset.harmonic], curves, opened && choice.stack);
      box.innerHTML = svg;
      box.nextElementSibling.textContent = note;
    });
    draw.pointOut(card, card.dataset.angle);
  }

  async function fillStrip(element) {
    const { sample, test } = drawn.get(element);
    const plots = await recorded.plotsOf(sample.uid).catch(() => null);
    if (!element.isConnected || element.dataset.near === undefined) return;
    const shown = plots ? onePerFile(plots, test) : [];
    element.querySelectorAll(".ov-picture").forEach((box, at) => {
      if (!shown[at]) { box.innerHTML = `<i class="ov-failed">The plot could not be loaded.</i>`; return; }
      const plot = shown[at], caption = [plot.temperatureK === null ? "" : recorded.temperatureName(plot), plot.device ? recorded.angleName(plot) : "", recorded.signalName(plot)].filter(Boolean).join(" · ");
      box.title = plot.file ?? "";
      box.innerHTML = `<i><img src="${escapeHtml(recorded.ROOT + plot.image)}" alt="" /></i><span>${plot.review.length ? `<b class="ov-review">to review</b> ` : ""}${escapeHtml(caption)}</span>`;
      if (plot.review.length) box.title += `: ${plot.review.join("; ")}`;
    });
    drawn.get(element).plots = shown;
  }

  function clear(element) {
    delete element.dataset.near;
    element.querySelectorAll(".ov-dial, .ov-box:not(.ov-none), .ov-picture i").forEach((box) => { box.textContent = ""; });
  }

  function fill(element) {
    element.dataset.near = "";
    void (element.matches(".ov-strip") ? fillStrip : fillBlock)(element);
  }
  const near = new IntersectionObserver((changes) => changes.forEach(({ target, isIntersecting }) => {
    if (isIntersecting) fill(target);
    else if (target.dataset.near !== undefined) clear(target);
  }), { rootMargin: "700px 0px" });

  // MARK: which cards, in which order

  const hasTest = (sample) => choice.view !== "test" || sample.tests?.[choice.test];
  const showsSweeps = () => choice.view === "sample" || choice.test === "AHE";

  function arrange() {
    if (!cards.size) return; // still loading
    const found = new Set(filteredSamples().map(({ id }) => id));
    const any = samples.some(({ uid }) => stars.has(uid)), only = any && choice.starred;
    byId("ov-starred").disabled = !any;
    byId("ov-starred").setAttribute("aria-pressed", String(only));
    const sort = showsSweeps() || choice.sort !== "difference" ? choice.sort : "name";
    const inView = samples.filter(hasTest);
    let count = 0;
    const sorted = order(samples.map((sample) => ({ ...sample, main: shownBlock(sample) })), sort).map((sample) => {
      const card = cards.get(sample.uid);
      card.hidden = !hasTest(sample) || !found.has(sample.id) || (only && !stars.has(sample.uid));
      if (!card.hidden) count += 1;
      return card;
    });
    // Moving a card would lose what is typed in it and where it is scrolled to, so only a new order moves any.
    if (sorted.some((card, at) => list.children[at] !== card)) list.append(...sorted);
    byId("ov-count").textContent = count === inView.length ? `${count} samples` : `${count} of ${inView.length} samples`;
  }

  function renderControls() {
    document.querySelectorAll("#library-mode-tabs button").forEach((button) => button.setAttribute("aria-pressed", String(button.dataset.view === (comparing() ? "compare" : choice.view))));
    const counts = {};
    samples.forEach((sample) => Object.keys(sample.tests ?? {}).forEach((key) => { counts[key] = (counts[key] ?? 0) + 1; }));
    if (cards.size && choice.view === "test" && !counts[choice.test]) choice.test = testsOf({ tests: counts })[0]?.key ?? "AHE";
    byId("ov-tests").hidden = comparing() || choice.view !== "test";
    byId("ov-tests").innerHTML = testsOf({ tests: counts }).map(({ key, name, sweep, files }) => `<button type="button" data-test="${escapeHtml(key)}" title="${escapeHtml(sweep)}" aria-pressed="${key === choice.test}">${escapeHtml(name)} <span>${files}</span></button>`).join("");
    const sorts = Object.keys(SORTS).filter((key) => key !== "difference" || showsSweeps()), sort = sorts.includes(choice.sort) ? choice.sort : "name";
    byId("ov-sort").innerHTML = sorts.map((key) => `<option value="${key}">${SORTS[key][0]}</option>`).join("");
    byId("ov-sort").value = sort;
    byId("ov-sort-note").textContent = SORTS[sort][1];
    document.querySelectorAll(".ov-sweeps").forEach((label) => { label.hidden = !showsSweeps(); });
    list.classList.toggle("ov-pictures-only", !showsSweeps());
    byId("ov-unplaced").hidden = !showsSweeps() || !byId("ov-unplaced").innerHTML;
  }

  function renderClosedCards() {
    samples.forEach((sample) => { if (cards.get(sample.uid).dataset.open === undefined) renderCard(sample); });
  }

  // MARK: opening in place

  // What stays in view inside an open card stops below its header, which takes two lines on a phone.
  const heads = new ResizeObserver(([{ target }]) => document.documentElement.style.setProperty("--ov-head", `${target.offsetHeight}px`));

  /** Puts the panels of the page into the card of the open Sample, or back beside the list of Compare. */
  function placePanels(card) {
    heads.disconnect();
    const panels = [".charts-panel", ".metadata-panel"].map((name) => document.querySelector(name));
    document.querySelector(".ov-detail")?.remove();
    if (card) {
      heads.observe(card.querySelector("header"));
      const detail = document.createElement("div");
      detail.className = "ov-detail";
      detail.append(...panels);
      card.append(detail);
    } else workspace.append(...panels);
  }

  function syncOpen() {
    const key = comparing() ? null : state.selectedKey;
    if (!cards.size || key === openKey) return;
    const [closing, opening] = [openKey, key].map((id) => samples.find((sample) => sample.id === id));
    openKey = key;
    placePanels(null);
    if (closing) {
      delete cards.get(closing.uid).dataset.open;
      renderCard(closing);
    }
    if (!opening) return;
    const card = cards.get(opening.uid);
    openState = { details: false, raw: false, blockKey: "", deviceKey: "" };
    card.dataset.open = "";
    markSeen([opening]);
    renderCard(opening);
    placePanels(card);
    syncDetailVisibility(card);
  }

  function closeSample() {
    state.selectedKey = null;
    renderSampleList();
    renderMetadata();
    renderChartsPanel();
  }

  function toggle(sample, card, test) {
    const before = card.querySelector("header").getBoundingClientRect().top;
    if (test) recorded.choose(sample.uid, test);
    if (openKey === sample.id && !test) closeSample();
    else selectSample(sample.id);
    // The header stays under the pointer: opening happens below it, closing takes away what was scrolled past.
    window.scrollBy(0, card.querySelector("header").getBoundingClientRect().top - before);
    card.querySelector(".ov-toggle").focus({ preventScroll: true });
    // The loops of an open Sample come first; every other test is in the recorded data below them.
    if (test && !(test === "AHE" && sample.blocks.length)) card.querySelector(".raw-plots")?.scrollIntoView();
  }

  function showView(view) {
    if (view === "compare") return comparing() ? undefined : setCompareMode("compare");
    const changed = choice.view !== view, wasComparing = comparing();
    choose({ view });
    if (changed) renderClosedCards();
    if (wasComparing) {
      setCompareMode("samples");
      cards.get(samples.find(({ id }) => id === openKey)?.uid)?.scrollIntoView();
    } else renderSampleList();
  }

  // MARK: new data and what could not be placed

  function markSeen(which) {
    seen = { ...seen, ...Object.fromEntries(which.map((sample) => [sample.uid, sample.stamp])) };
    keep(SEEN, seen);
    showNew();
  }
  function showNew() {
    const fresh = samples.filter((sample) => sample.stamp && sample.stamp !== seen[sample.uid]).length;
    byId("ov-seen").hidden = !fresh;
    byId("ov-seen").textContent = `${fresh} with new data · mark as seen`;
  }

  function listUnplaced() {
    const all = samples.flatMap((sample) => sample.unplaced.map((item) => ({ ...item, sample })));
    const reasons = new Map();
    all.forEach((item) => { const key = item.reasons.join(", "); reasons.set(key, [...(reasons.get(key) ?? []), item]); });
    // A file with an unread label gives an X and a Y loop; it is one line here.
    const filesOf = (items) => [...new Map(items.map((item) => [item.loop.id.split("/")[0], item])).values()];
    byId("ov-unplaced").innerHTML = all.length ? `<h2>${all.length} not placed, from ${filesOf(all).length} files</h2><p>A label of these AHE loops could not be read. They are not in any plot above; their own plots are in the recorded data of the sample.</p>${
      [...reasons].map(([reason, items]) => `<details><summary>${escapeHtml(reason)} <span>${filesOf(items).length}</span></summary><ul>${filesOf(items).map(({ sample, loop }) => `<li><a href="./index.html?sample=${encodeURIComponent(sample.id)}">${escapeHtml(sample.name)}</a> ${escapeHtml(loop.file)}</li>`).join("")}</ul></details>`).join("")}` : "";
  }

  function showPending() {
    const waiting = els.search.value.trim() ? [] : state.pending ?? [];
    byId("ov-pending").hidden = !waiting.length;
    byId("ov-pending").textContent = `Awaiting SpinLab: ${waiting.map(({ fields }) => pendingSampleName(fields)).join(", ")}`;
  }

  // MARK: loading

  /** Every Sample of the Library, with what SpinLab recorded of it. Again after each publish. */
  async function load() {
    const library = state.library;
    published = library;
    let overview = { samples: [] }, problem = "";
    if (library.samples.some((sample) => sample.rawPlotCount)) {
      try { overview = await recorded.overview(); } catch { problem = "The recorded data could not be loaded."; }
    }
    if (published !== library) return; // published again meanwhile
    const data = new Map(overview.samples.map((sample) => [sample.uid, sample]));
    placePanels(null);
    openKey = null;
    samples = build(library.samples.map((sample) => {
      const uid = sample.sampleUID ?? sample.id;
      return { loops: [], series: [], tests: {}, newest: "", stamp: "", ...data.get(uid), uid, id: sample.id, name: sample.displayName || sample.id };
    }));
    byId("ov-problem").hidden = !problem;
    byId("ov-problem").textContent = problem;
    const temperatures = [...new Set(samples.flatMap((sample) => sample.blocks.map((block) => block.temperatureK)))].sort((a, b) => a - b);
    byId("ov-temperature").innerHTML = byId("ov-temperature").options[0].outerHTML + temperatures.map((value) => `<option value="${value}">${value} K</option>`).join("");
    if (!temperatures.includes(Number(choice.temperature))) choice.temperature = "";
    byId("ov-temperature").value = choice.temperature;
    byId("ov-infer").checked = choice.infer;
    // On the first visit everything is new, so nothing is marked.
    if (!seen && !problem) markSeen(samples);
    seen ??= {};
    list.textContent = "";
    cards = new Map(samples.map((sample) => {
      const card = document.createElement("article");
      card.className = "ov-card";
      card.dataset.uid = sample.uid;
      return [sample.uid, card];
    }));
    stars.start({ libraryId: library.libraryId, samples: overview.samples }, starChanged);
    renderControls(); // settles the test before the cards are drawn
    samples.forEach(renderCard);
    listUnplaced();
    if (!problem) showNew();
    renderSampleList();
    if (openKey) cards.get(samples.find(({ id }) => id === openKey).uid).scrollIntoView();
  }

  function starChanged(uid) {
    const card = cards.get(uid);
    if (!card) return; // a Sample that is not published any more
    card.querySelector(".ov-star").replaceWith(document.createRange().createContextualFragment(stars.html(uid)));
    card.querySelector(".ov-star-failed")?.remove();
    card.querySelector("header").insertAdjacentHTML("afterend", stars.problemHtml(uid));
    arrange();
  }

  // MARK: events

  function attach() {
    list.addEventListener("click", (event) => {
      const card = event.target.closest(".ov-card");
      if (!card || event.target.closest(".ov-detail")) return;
      const sample = samples.find(({ uid }) => uid === card.dataset.uid), on = (selector) => event.target.closest(selector);
      if (on(".ov-star")) return void stars.toggle(sample);
      if (on(".ov-compare")) return compareSelectedSample();
      if (on(".ov-drawer-notes")) {
        openState.details = !openState.details;
        on(".ov-drawer-notes").setAttribute("aria-expanded", String(openState.details));
        syncDetailVisibility(card);
        if (openState.details) card.querySelector(".metadata-panel")?.scrollIntoView({ block: "nearest" });
        return;
      }
      if (on(".ov-drawer-raw")) {
        openState.raw = !openState.raw;
        on(".ov-drawer-raw").setAttribute("aria-expanded", String(openState.raw));
        syncDetailVisibility(card);
        if (openState.raw) card.querySelector(".charts-panel")?.scrollIntoView({ block: "nearest" });
        return;
      }
      if (on(".ov-fig-box")) {
        const figCard = on(".ov-fig-card");
        const drillTest = figCard?.dataset.drillTest;
        if (drillTest) recorded.choose(sample.uid, drillTest);
        openState.raw = true;
        card.querySelector(".ov-drawer-raw")?.setAttribute("aria-expanded", "true");
        syncDetailVisibility(card);
        card.querySelector(".raw-plots, .charts-panel")?.scrollIntoView({ block: "nearest" });
        return;
      }
      if (on(".ov-measured-tests button")) {
        const testKey = on(".ov-measured-tests button").dataset.test;
        if (card.dataset.open !== undefined) {
          recorded.choose(sample.uid, testKey);
          openState.raw = true;
          card.querySelector(".ov-drawer-raw")?.setAttribute("aria-expanded", "true");
          syncDetailVisibility(card);
          card.querySelector(".raw-plots, .charts-panel")?.scrollIntoView({ block: "nearest" });
          return;
        }
        return toggle(sample, card, testKey);
      }
      if (on(".ov-stack")) {
        choose({ stack: !choice.stack });
        return renderCard(sample);
      }
      if (on(".ov-picture")) {
        const { plots = [] } = drawn.get(on(".ov-strip")), at = [...on(".ov-strip").querySelectorAll(".ov-picture")].indexOf(on(".ov-picture"));
        return plots[at] ? recorded.openPictures(plots, at) : undefined;
      }
      if (draw.pointedOut(event, card)) return;
      if (on(".ov-enlarge, .ov-loops .ov-box:not(.ov-none)")) return void window.SpinLabOverviewLarge.open(sample, drawn.get(on(".ov-block")).block, Number(on(".ov-panel").dataset.harmonic));
      if (on(".ov-toggle, .ov-card > header")) toggle(sample, card);
    });
    list.addEventListener("change", (event) => {
      const card = event.target.closest(".ov-card");
      if (!card) return;
      const sample = samples.find(({ uid }) => uid === card.dataset.uid);
      if (!sample) return;
      if (event.target.matches(".ov-angle-block")) {
        openState.blockKey = event.target.value;
        renderCard(sample);
      } else if (event.target.matches(".ov-temp-device")) {
        openState.deviceKey = event.target.value;
        renderCard(sample);
      }
    });
    byId("library-mode-tabs").addEventListener("click", (event) => { if (event.target.dataset.view) showView(event.target.dataset.view); });
    byId("ov-tests").addEventListener("click", (event) => {
      const button = event.target.closest("[data-test]");
      if (!button) return;
      choose({ test: button.dataset.test });
      renderClosedCards();
      renderSampleList();
    });
    byId("ov-starred").addEventListener("click", () => { choose({ starred: !choice.starred }); arrange(); });
    byId("ov-sort").addEventListener("change", (event) => { choose({ sort: event.target.value }); renderControls(); arrange(); });
    byId("ov-temperature").addEventListener("change", (event) => { choose({ temperature: event.target.value }); renderClosedCards(); arrange(); });
    byId("ov-infer").addEventListener("change", (event) => {
      choose({ infer: event.target.checked });
      document.querySelectorAll(".ov-block").forEach((element) => {
        const legend = element.querySelector(".ov-legend");
        if (legend) legend.outerHTML = draw.legend(choice.infer);
        if (element.dataset.near !== undefined) fill(element);
      });
    });
    byId("ov-seen").addEventListener("click", () => {
      markSeen(samples);
      document.querySelectorAll(".ov-new").forEach((tag) => tag.remove());
    });
    // The header of an open Sample stops below the bar, whatever height the bar has on this screen.
    const bar = document.querySelector(".ov-bar");
    new ResizeObserver(() => document.documentElement.style.setProperty("--ov-bar", `${bar.offsetHeight}px`)).observe(bar);
  }

  registerFeature({
    attachEvents(base) {
      base();
      attach();
    },
    // The panels go to their place before the page fills them.
    renderSampleList(base) {
      document.body.classList.toggle("lib-compare", comparing());
      document.body.classList.toggle("lib-cards", !comparing());
      base();
      syncOpen();
      renderControls();
      arrange();
      showPending();
    },
    stepSelectedSample(base, delta) {
      if (comparing()) base(delta);
    },
    reRender(base) {
      base();
      if (state.library !== published) void load();
    },
  });
})();
