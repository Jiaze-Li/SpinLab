// Pure white v2 sample Library (overview.js): aligned List (default), Plots, and single-sample view.
// Objective data only — no scoring, clarity weighting, "Clearest of each sample", or review flags (#936, #947, #926).
(function () {
  const { build, blockAt, newestFirst, order, testOf, testsOf, onePerFile, substrateInfo, extractGrowthFields } = window.SpinLabOverview;
  const draw = window.SpinLabOverviewDraw, stars = window.SpinLabOverviewStars, recorded = window.SpinLabRawPlots;
  const KEPT = "spinlab.library.v2", SEEN = "spinlab.library.seen", STRIP = 3;
  const FIXED_TESTS = ["AHE", "RT", "MR", "rotation", "IV", "AFM", "RSM"];
  const SHORT_TEST = { AHE: "AHE", RT: "R–T", MR: "MR", rotation: "Rot", IV: "I–V", AFM: "AFM", RSM: "RSM" };
  const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  const list = byId("ov-list"), detailDock = byId("ov-detail-dock");

  const read = (key) => { try { return JSON.parse(localStorage.getItem(key)); } catch { return null; } };
  const keep = (key, value) => { try { localStorage.setItem(key, JSON.stringify(value)); } catch { /* private window */ } };
  const savedChoice = read(KEPT) ?? {};
  const choice = {
    view: "list", test: "AHE", sort: "newest", plane: null,
    material: "all", orientation: "all", measuredOnly: true,
    minAngles: 0, starred: false, needAngles: false, showPaused: false,
    ...savedChoice,
  };
  // Normalize any legacy values persisted from before v2.
  if (choice.view === "sample") choice.view = "list";
  if (choice.view === "test") choice.view = "scan";
  if (choice.view !== "list" && choice.view !== "scan") choice.view = "list";
  if (choice.sort !== "newest" && choice.sort !== "name") choice.sort = "newest";
  if (typeof choice.plane === "string" && ["XY", "YZ", "XZ"].includes(choice.plane.toUpperCase())) choice.plane = choice.plane.toUpperCase();
  else choice.plane = null;

  let seen = read(SEEN);
  let samples = [], cards = new Map(), cardTemp = new Map(), drawn = new WeakMap(), figData = new WeakMap(), published = null, openKey = null;
  let openState = { details: false, raw: false, blockKey: "", deviceKey: "", mrChannel: "", rotPlane: "", angHarmonic: null, inferPetals: false, vtMode: "1w" };
  let nextOpenRaw = false;
  let openMenuUid = null;
  let availablePlanes = [];
  let activePlane = null;
  const CF = () => window.SpinLabCombinedFigures ?? null;
  const choose = (change) => { Object.assign(choice, change); keep(KEPT, choice); };
  const isMeasured = (sample) => Object.keys(sample.tests ?? {}).length > 0 || (sample.rawPlotCount ?? 0) > 0;

  function formatShortDate(iso) {
    if (!iso) return "";
    const d = new Date(iso);
    if (Number.isNaN(d.getTime())) return String(iso).slice(0, 10);
    const nowYear = new Date().getFullYear();
    return d.getFullYear() === nowYear
      ? `${MONTHS[d.getMonth()]} ${d.getDate()}`
      : `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
  }

  function sampleCoverage(sample) {
    const angles = new Set();
    const temps = new Set();
    (sample.blocks ?? []).forEach((b) => {
      temps.add(b.temperatureK);
      Object.values(b.harmonics).forEach((h) => h.angles.forEach(({ angle }) => angles.add(angle)));
    });
    return { angles: angles.size, temps: temps.size };
  }

  function needsTreatmentLabel(sample) {
    const sub = sample.subInfo;
    if (!sub?.orientation || !sub.treatment) return false;
    // Show inline treatment when the substrate string itself did not already carry a leading treatment prefix.
    return !/^(?:(?:HF|b|o)\s+)/i.test(sub.raw);
  }

  function moreMenuHtml(sample) {
    const paused = stars.isPaused(sample.uid);
    const needAng = stars.needsAngles(sample.uid);
    const menuOpen = openMenuUid === sample.uid;
    return `<div class="ov-more-wrap">
      <button type="button" class="ov-more-btn" aria-label="More actions" aria-haspopup="menu" aria-expanded="${menuOpen}">⋯</button>
      <div class="ov-more-menu" role="menu"${menuOpen ? "" : " hidden"}>
        <button type="button" role="menuitemcheckbox" aria-checked="${needAng}" data-flag="needAngles">${needAng ? "Remove Add angles" : "Add angles"}</button>
        <button type="button" role="menuitemcheckbox" aria-checked="${paused}" data-flag="paused">${paused ? "Resume sample" : "Pause sample"}</button>
      </div>
    </div>`;
  }

  function flagTagsHtml(sample) {
    const parts = [];
    if (stars.needsAngles(sample.uid)) parts.push(`<span class="ov-flag-inline">· Add angles</span>`);
    if (stars.isPaused(sample.uid)) parts.push(`<span class="ov-flag-inline ov-flag-paused">· Paused</span>`);
    return parts.join("");
  }

  function harmonicTag(sample) {
    const hs = new Set();
    (sample.blocks ?? []).forEach((b) => Object.keys(b.harmonics).forEach((h) => hs.add(Number(h))));
    if (!hs.size) return "";
    return ` ${[1, 2, 3].filter((h) => hs.has(h)).join("·")}ω`;
  }

  // MARK: List view (aligned 4 Growth sub-columns + 7 fixed Measured slots)

  function renderListHead() {
    const head = byId("ov-list-head");
    const show = choice.view === "list";
    head.hidden = !show;
    if (!show) return;
    head.innerHTML = `
      <div class="ov-lh-sample">Sample</div>
      <div class="ov-lh-growth"><span>T</span><span>P_O2</span><span>E</span><span>Pulses</span></div>
      <div class="ov-lh-measured"><span>AHE</span><span>R–T</span><span>MR</span><span>Rot</span><span>I–V</span><span>AFM</span><span>RSM</span></div>
      <div class="ov-lh-coverage">Coverage</div>
      <div class="ov-lh-latest">Latest</div>`;
  }

  function listRowHtml(sample) {
    const g = sample.growthFields;
    const cov = sampleCoverage(sample);
    const covText = cov.angles || cov.temps
      ? `${cov.angles} angle${cov.angles === 1 ? "" : "s"} · ${cov.temps} temp${cov.temps === 1 ? "" : "s"}`
      : "—";
    const latestText = sample.newest ? formatShortDate(sample.newest) : (isMeasured(sample) ? "No date" : "—");
    const treat = needsTreatmentLabel(sample) ? `<span class="ov-treat">${escapeHtml(sample.subInfo.treatment)}</span>` : "";
    const fresh = seen && sample.stamp && sample.stamp !== seen[sample.uid] ? `<span class="ov-new-dot" title="New data">New</span>` : "";
    const gCell = (field) => field ? `<span title="${escapeHtml(field.fullDisplay)}">${escapeHtml(field.display)}</span>` : `<span class="ov-empty-cell">—</span>`;
    const mCells = FIXED_TESTS.map((key) => {
      if (!sample.tests?.[key]) return `<span class="ov-m-slot ov-m-empty" aria-hidden="true"></span>`;
      const label = key === "AHE" ? `AHE${harmonicTag(sample)}` : SHORT_TEST[key];
      return `<span class="ov-m-slot">${escapeHtml(label)}</span>`;
    }).join("");
    return `<header class="ov-row">
      <div class="ov-row-sample">
        ${stars.html(sample.uid)}
        <h2 class="ov-row-name">${escapeHtml(sample.name)}</h2>
        ${treat}${fresh}${flagTagsHtml(sample)}
      </div>
      <div class="ov-row-growth">${gCell(g.temperature)}${gCell(g.oxygen)}${gCell(g.energy)}${gCell(g.pulses)}</div>
      <div class="ov-row-measured">${mCells}</div>
      <div class="ov-row-coverage">${escapeHtml(covText)}</div>
      <div class="ov-row-latest">
        <span>${escapeHtml(latestText)}</span>
        ${moreMenuHtml(sample)}
        <button type="button" class="ov-toggle ov-row-open" aria-expanded="false" aria-label="Open ${escapeHtml(sample.name)}">›</button>
      </div>
    </header>
    ${stars.problemHtml(sample.uid)}`;
  }

  // MARK: Scan by plot view

  function compactGrowthLine(sample) {
    const g = sample.growthFields;
    return [g.temperature?.display, g.oxygen?.display, g.energy?.display, g.pulses?.display].filter(Boolean).join(" · ");
  }

  function scanHeaderHtml(sample, currentText) {
    const treat = needsTreatmentLabel(sample) ? `<span class="ov-treat">${escapeHtml(sample.subInfo.treatment)}</span>` : "";
    const gText = compactGrowthLine(sample);
    return `<header class="ov-scan-head">
      <div class="ov-scan-left">
        ${stars.html(sample.uid)}
        <h2 class="ov-scan-name">${escapeHtml(sample.name)}</h2>
        ${treat}
        ${currentText ? `<span class="ov-scan-meta">${escapeHtml(currentText)}</span>` : ""}
        ${flagTagsHtml(sample)}
      </div>
      <div class="ov-scan-right">
        ${gText ? `<span class="ov-scan-growth">${escapeHtml(gText)}</span>` : ""}
        <div class="ov-scan-actions">
          ${moreMenuHtml(sample)}
          <button type="button" class="ov-toggle ov-scan-open" aria-expanded="false" aria-label="Open ${escapeHtml(sample.name)}">›</button>
        </div>
      </div>
    </header>
    ${stars.problemHtml(sample.uid)}`;
  }

  function spreadSummary(block) {
    return [1, 2, 3]
      .filter((h) => block.harmonics[h]?.spread != null)
      .map((h) => `${h}ω ${Math.round(block.harmonics[h].spread * 100)}%`)
      .join(" · ");
  }

  function sampleTemps(sample) {
    return [...new Set((sample.blocks ?? []).map((b) => b.temperatureK))].sort((a, b) => a - b);
  }

  function cardTemperature(sample) {
    const saved = cardTemp.get(sample.uid);
    if (saved !== undefined && blockAt(sample, saved)) return saved;
    return sample.main?.temperatureK ?? sampleTemps(sample)[0] ?? null;
  }

  function cardTempsHtml(temps, activeT) {
    if (!temps.length) return "";
    if (temps.length === 1) {
      return `<div class="ov-card-temps"><span class="ov-card-temp ov-card-temp-single" data-card-temp="${temps[0]}">${temps[0]} K</span></div>`;
    }
    return `<div class="ov-card-temps" role="group" aria-label="Temperature">${temps.map((t) => `<button type="button" class="ov-card-temp" data-card-temp="${t}" aria-pressed="${t === activeT}">${t} K</button>`).join("")}</div>`;
  }

  function scanAheHtml(sample) {
    const temps = sampleTemps(sample);
    const targetT = cardTemperature(sample);
    const block = targetT !== null ? blockAt(sample, targetT) : sample.main;
    if (!block) {
      return {
        blocks: [],
        headerCurrent: "",
        html: `${scanHeaderHtml(sample, "")}
          <div class="ov-empty-frame"><p class="ov-empty-title">No AHE measurements</p></div>`,
      };
    }
    const harmonics = Object.values(block.harmonics);
    const spread = spreadSummary(block);
    const panels = [1, 2, 3].map((h) => {
      const item = block.harmonics[h];
      if (!item) {
        return `<div class="ov-panel" data-harmonic="${h}"><div class="ov-panel-head"><span class="ov-panel-title ov-muted">${h}ω R<sub>xy</sub></span><span class="ov-panel-unit">μ₀H (T)</span></div><div class="ov-box ov-none">No ${h}ω</div></div>`;
      }
      return `<div class="ov-panel" data-harmonic="${h}"><div class="ov-panel-head"><span class="ov-panel-title">${h}ω R<sub>xy</sub></span><span class="ov-panel-unit">μ₀H (T)</span></div><button type="button" class="ov-enlarge" aria-label="Enlarge ${h}ω at ${draw.conditions(block)}">⤢</button><div class="ov-box"></div><p class="ov-scale">&nbsp;</p></div>`;
    }).join("");
    return {
      blocks: [block],
      html: `${scanHeaderHtml(sample, draw.current(block.currentMA))}
        ${cardTempsHtml(temps, block.temperatureK)}
        <div class="ov-block" data-block-key="${escapeHtml(blockKeyOf(block))}" data-temperature="${block.temperatureK}" data-current="${block.currentMA}">
          <div class="ov-loops">${panels}</div>
          <div class="ov-scan-footer">${harmonics.length ? draw.keyHtml(harmonics) : "<span></span>"}<span class="ov-spread">${escapeHtml(spread)}</span></div>
        </div>`,
    };
  }

  function stripHtml({ key, name, sweep, files }) {
    const boxes = Math.min(STRIP, files);
    return `<section class="ov-strip" data-test="${escapeHtml(key)}"><h3>${escapeHtml(name)} <span>${escapeHtml(sweep)}${files > boxes ? ` · ${boxes} of ${files} files` : ""}</span></h3>
      <div class="ov-pictures-row">${`<button type="button" class="ov-picture"><i></i><span>&nbsp;</span></button>`.repeat(boxes)}</div></section>`;
  }

  function scanOtherTestHtml(sample, testKey) {
    const tests = testsOf(sample);
    const info = tests.find((t) => t.key === testKey);
    if (!info) return `${scanHeaderHtml(sample, "")}<p class="ov-missing">No ${escapeHtml(testOf(testKey).name)} data</p>`;
    const hasSeries = ["RT", "MR", "rotation", "IV"].includes(testKey) && (sample.series ?? []).some((e) => e.test === testKey);
    if (testKey === "rotation" && hasSeries) {
      return `${scanHeaderHtml(sample, "")}<div class="ov-scan-combined ov-scan-rot" data-test="rotation" data-drill-test="rotation">
        <div class="ov-scan-rot-grid">
          <div class="ov-panel" data-rot-panel="rxx"><div class="ov-panel-head"><span class="ov-panel-title">R<sub>xx</sub></span><span class="ov-panel-unit">φ (deg)</span></div><div class="ov-box ov-fig-box"><div class="ov-fig-placeholder">Loading…</div></div></div>
          <div class="ov-panel" data-rot-panel="rxy"><div class="ov-panel-head"><span class="ov-panel-title">R<sub>xy</sub></span><span class="ov-panel-unit">φ (deg)</span></div><div class="ov-box ov-fig-box"><div class="ov-fig-placeholder">Loading…</div></div></div>
        </div>
        <div class="ov-scan-rot-foot"></div>
      </div>`;
    }
    if (hasSeries) {
      return `${scanHeaderHtml(sample, "")}<div class="ov-scan-combined" data-test="${escapeHtml(testKey)}"><div class="ov-fig-box ov-scan-fig-box"><div class="ov-fig-placeholder">Loading…</div></div></div>`;
    }
    return `${scanHeaderHtml(sample, "")}${stripHtml(info)}`;
  }

  // MARK: Single-sample opened view (#922 layout + 3 fixes + local inferred half)

  function growthLine(sample) {
    const g = sample.growthFields;
    const parts = [g.material?.display, sample.subInfo?.raw, g.temperature?.fullDisplay, g.oxygen?.fullDisplay, g.energy?.fullDisplay, g.pulses?.fullDisplay].filter(Boolean);
    return parts.join(" · ");
  }

  function blockKeyOf(block) {
    if (block.groupID) return `g:${block.groupID}`;
    const freq = Number.isFinite(block.frequencyHz) ? block.frequencyHz : "unknown";
    return `exact:${block.temperatureK}|${Number(block.currentMA.toFixed(3))}|${freq}`;
  }

  function figSlotHtml(id, label, testKey, placeholderText) {
    return `<div class="ov-fig-slot" data-fig-id="${escapeHtml(id)}" data-drill-test="${escapeHtml(testKey)}">
      <span class="ov-fig-slot-label">${escapeHtml(label)}</span>
      <div class="ov-fig-box" role="button" tabindex="0" aria-label="Open recorded plots for ${escapeHtml(label)}">
        <div class="ov-fig-placeholder">${escapeHtml(placeholderText)}</div>
      </div>
    </div>`;
  }

  function figTileHtml(id, title, subtitle, testKey, placeholderText) {
    return `<article class="ov-fig-tile" data-fig-id="${escapeHtml(id)}" data-drill-test="${escapeHtml(testKey)}">
      <div class="ov-fig-tile-head"><h4>${escapeHtml(title)}</h4><span>${escapeHtml(subtitle)}</span></div>
      <div class="ov-fig-box" role="button" tabindex="0" aria-label="Open recorded plots for ${escapeHtml(title)}">
        <div class="ov-fig-placeholder">${escapeHtml(placeholderText)}</div>
      </div>
    </article>`;
  }

  function preferredBlock(sample) {
    if (openState.blockKey) {
      const saved = sample.blocks.find((b) => blockKeyOf(b) === openState.blockKey);
      if (saved) return saved;
    }
    // Fix 1 (#922): follow the card's selected temperature (never "clearest").
    const selectedT = cardTemperature(sample);
    if (selectedT !== null) {
      const atTemp = blockAt(sample, selectedT);
      if (atTemp) return atTemp;
    }
    return sample.blocks[0] ?? null;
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
    const hasAFM = tests.some((t) => t.key === "AFM");
    const hasRSM = tests.some((t) => t.key === "RSM");
    const activeBlock = preferredBlock(sample);
    const activeDevice = tempDevices.includes(openState.deviceKey) ? openState.deviceKey : (tempDevices[0] ?? "");
    const parts = [];

    if (hasAngleComp && activeBlock) {
      const bOpts = sample.blocks.map((b) => `<option value="${escapeHtml(blockKeyOf(b))}"${b === activeBlock ? " selected" : ""}>${escapeHtml(draw.conditions(b))}</option>`).join("");
      const availableAngH = [1, 2, 3].filter((h) => (activeBlock.harmonics[h]?.angles?.length ?? 0) >= 3);
      const activeAngH = availableAngH.includes(openState.angHarmonic) ? openState.angHarmonic : (availableAngH[0] ?? null);
      const palette = CF()?.SERIES ?? ["#1F77B4", "#FF7F0E", "#2CA02C", "#D62728", "#0F766E", "#8C564B"];
      const angleSet = [...new Set(Object.values(activeBlock.harmonics).flatMap((h) => h.angles.map((a) => a.angle)))].sort((a, b) => a - b);
      const keyHtml = angleSet.length ? `<div class="ov-angle-key">${angleSet.map((a, i) => `<span class="ov-angle-key-item"><i class="ov-angle-key-swatch" style="background:${palette[i % palette.length]}"></i>${escapeHtml(a)}°</span>`).join("")}</div>` : "";
      const angSwitchHtml = availableAngH.length
        ? `<div class="ov-seg-mini" role="group" aria-label="Harmonic">${availableAngH.map((h) => `<button type="button" class="ov-ang-harmonic-btn" data-harmonic="${h}" aria-pressed="${h === activeAngH}">${h}ω</button>`).join("")}</div>`
        : "";
      parts.push(`<div class="ov-row-1${activeAngH ? "" : " ov-single"} ov-angle-sec" data-block-key="${escapeHtml(blockKeyOf(activeBlock))}">
        <section class="ov-group-card">
          <div class="ov-group-head"><h3>Angle comparison — 1ω, 2ω, 3ω</h3><select class="ov-angle-block" aria-label="Condition">${bOpts}</select></div>
          <div class="ov-inner-3">${[1, 2, 3].map((h) => figSlotHtml(`ang-${h}`, `${h}ω (${draw.SIGNAL[h]})`, "AHE", `${h}ω`)).join("")}</div>
          ${keyHtml}
        </section>
        ${activeAngH ? `<section class="ov-group-card" data-fig-id="ang-dep" data-drill-test="AHE">
          <div class="ov-group-head">
            <h3>Angular dependence</h3>
            <div class="ov-head-controls">
              ${angSwitchHtml}
              <label class="ov-local-infer"><input type="checkbox" class="ov-infer-local"${openState.inferPetals ? " checked" : ""} /> Inferred half</label>
            </div>
          </div>
          <div class="ov-fig-box" role="button" tabindex="0" aria-label="Open recorded plots for Angular dependence"><div class="ov-fig-placeholder">Loading…</div></div>
        </section>` : ""}
      </div>`);
    }

    if (hasTempEvol && activeDevice) {
      const dOpts = tempDevices.map((d) => `<option value="${escapeHtml(d)}"${d === activeDevice ? " selected" : ""}>Device ${escapeHtml(d)}</option>`).join("");
      const { hasVt1, hasVt3, hasVtHc, activeVtMode } = resolveVtMode(sample, activeDevice);
      const vtModes = [["1w", "1ω", hasVt1], ["3w", "3ω", hasVt3], ["hc", "Hc", hasVtHc]];
      const hasAnyVt = Boolean(activeVtMode);
      const showVtCard = hasAnyVt || tempDevices.some((dev) => {
        const devLoops = (sample.loops ?? []).filter((l) => l.device === dev);
        return new Set(devLoops.filter((l) => l.harmonic === 1 && Number.isFinite(l.temperatureK) && Number.isFinite(l.deltaR)).map((l) => l.temperatureK)).size >= 2
          || new Set(devLoops.filter((l) => l.harmonic === 3 && Number.isFinite(l.temperatureK) && Number.isFinite(l.deltaR)).map((l) => l.temperatureK)).size >= 2
          || new Set(devLoops.filter((l) => Number.isFinite(l.temperatureK) && Number.isFinite(l.hcT)).map((l) => l.temperatureK)).size >= 2;
      });
      const vtBtns = `<div class="ov-seg-mini" role="group" aria-label="Quantity vs T">${vtModes.map(([k, lbl, ok]) => `<button type="button" class="ov-vt-mode-btn" data-vt-mode="${k}" aria-pressed="${activeVtMode === k}"${ok ? "" : " disabled"}>${lbl}</button>`).join("")}</div>`;
      parts.push(`<div class="ov-row-2${showVtCard ? "" : " ov-single"} ov-temp-sec" data-device="${escapeHtml(activeDevice)}">
        <section class="ov-group-card" data-fig-id="temp-stack" data-drill-test="AHE">
          <div class="ov-group-head"><h3>Temperature evolution — stacked</h3><select class="ov-temp-device" aria-label="Device">${dOpts}</select></div>
          <div class="ov-fig-box" role="button" tabindex="0" aria-label="Open recorded plots for Temperature evolution"><div class="ov-fig-placeholder">Loading…</div></div>
        </section>
        ${showVtCard ? `<section class="ov-group-card" data-fig-id="temp-vt" data-drill-test="AHE">
          <div class="ov-group-head"><h3>R_AHE vs T</h3>${vtBtns}</div>
          <div class="ov-fig-box" role="button" tabindex="0" aria-label="Open recorded plots for R_AHE vs T"><div class="ov-fig-placeholder">Loading…</div></div>
        </section>` : ""}
      </div>`);
    }

    const row3 = [];
    if (hasRT) row3.push(figTileHtml("rt", "R–T overlay", "true values", "RT", "R–T"));
    if (hasMR) {
      const mrChannels = [...new Set(series.filter((e) => e.test === "MR" && e.signal).map((e) => e.signal))].sort();
      const activeMr = mrChannels.includes(openState.mrChannel) ? openState.mrChannel : (mrChannels[0] ?? "");
      const mrCtrl = mrChannels.length > 1
        ? `<select class="ov-mr-channel" aria-label="MR channel">${mrChannels.map((ch) => `<option value="${escapeHtml(ch)}"${ch === activeMr ? " selected" : ""}>${escapeHtml(ch)}</option>`).join("")}</select>`
        : `<span>SpinLab MR (%)</span>`;
      row3.push(`<article class="ov-fig-tile ov-stack-tile" data-fig-id="mr" data-drill-test="MR" data-mr-channel="${escapeHtml(activeMr)}">
        <div class="ov-fig-tile-head"><h4>MR (%) stacked</h4>${mrCtrl}</div>
        <div class="ov-fig-box" role="button" tabindex="0" aria-label="Open recorded plots for MR (%) stacked">
          <div class="ov-fig-placeholder">MR</div>
        </div>
      </article>`);
    }
    if (hasRot) {
      const rPlanes = sampleRotationPlanes(sample);
      const activeDetailPlane = rPlanes.includes(openState.rotPlane) ? openState.rotPlane : (rPlanes[0] ?? "XY");
      const planeCtrl = rPlanes.length >= 2
        ? `<div class="ov-seg-mini" role="group" aria-label="Rotation plane">${rPlanes.map((p) => `<button type="button" class="ov-rot-plane-btn" data-plane="${escapeHtml(p)}" aria-pressed="${p === activeDetailPlane}">${escapeHtml(p)}</button>`).join("")}</div>`
        : `<span>Rxx / Rxy</span>`;
      row3.push(`<article class="ov-fig-tile" data-fig-id="rot" data-drill-test="rotation" data-rot-plane="${escapeHtml(activeDetailPlane)}">
        <div class="ov-fig-tile-head"><h4>${escapeHtml(activeDetailPlane)} Rotation</h4>${planeCtrl}</div>
        <div class="ov-fig-box" role="button" tabindex="0" aria-label="Open recorded plots for ${escapeHtml(activeDetailPlane)} Rotation">
          <div class="ov-fig-placeholder">Rotation</div>
        </div>
      </article>`);
    }
    if (hasIV) row3.push(figTileHtml("iv", "I–V linear fit", "SpinLab fit", "IV", "I–V"));
    if (hasAFM) row3.push(figTileHtml("map-afm", "AFM surface map", "existing PNG", "AFM", "AFM"));
    if (hasRSM) row3.push(figTileHtml("map-rsm", "RSM map", "existing PNG", "RSM", "RSM"));
    if (row3.length) parts.push(`<div class="ov-row-3" data-count="${row3.length}">${row3.join("")}</div>`);

    if (!parts.length) {
      const blockList = sample.blocks.map((block) => `<section class="ov-block" data-block-key="${escapeHtml(blockKeyOf(block))}" data-temperature="${block.temperatureK}" data-current="${block.currentMA}"><h3>${draw.conditions(block)}</h3><div class="ov-loops">${[1, 2, 3].map((h) => `<div class="ov-panel" data-harmonic="${h}"><div class="ov-panel-head"><span class="ov-panel-title">${h}ω R<sub>xy</sub></span></div>${block.harmonics[h] ? `<div class="ov-box"></div><p class="ov-scale">&nbsp;</p>` : `<div class="ov-box ov-none">No ${h}ω</div>`}</div>`).join("")}</div></section>`).join("");
      parts.push(`<div class="ov-blocks">${blockList}</div>${tests.filter((t) => t.key !== "AHE").map((t) => stripHtml(t)).join("")}`);
    }
    return `<div class="ov-open-body">${parts.join("")}</div>`;
  }

  function excitationLabelOf(source) {
    if (!source) return "";
    return [
      Number.isFinite(source.currentMA) ? draw.current(source.currentMA) : "",
      Number.isFinite(source.frequencyHz) ? `${Number(source.frequencyHz.toPrecision(3))} Hz` : "",
    ].filter(Boolean).join(", ");
  }

  function excitationMatches(e, targetI, targetF) {
    return Number.isFinite(e.currentMA) && Number.isFinite(targetI)
      && Math.abs(e.currentMA) === Math.abs(targetI)
      && (Number.isFinite(e.frequencyHz) ? e.frequencyHz : null) === targetF;
  }

  function resolveTempExcitation(sample, dev, items) {
    const devItems = (items ?? []).filter((e) => e.device === dev);
    const block = preferredBlock(sample);
    if (block?.excitationGroupID) {
      const targetExID = block.excitationGroupID;
      const targetI = Number.isFinite(block.currentMA) ? block.currentMA : undefined;
      const targetF = Number.isFinite(block.frequencyHz) ? block.frequencyHz : null;
      const match = (e) => e.excitationGroupID === targetExID;
      return {
        excitationGroupID: targetExID,
        currentMA: targetI,
        frequencyHz: targetF,
        label: excitationLabelOf(block),
        hasMatch: devItems.some(match),
        explicit: true,
        match,
      };
    }
    if (block && Number.isFinite(block.currentMA)) {
      const targetI = block.currentMA;
      const targetF = Number.isFinite(block.frequencyHz) ? block.frequencyHz : null;
      const match = (e) => excitationMatches(e, targetI, targetF);
      return {
        currentMA: targetI,
        frequencyHz: targetF,
        label: excitationLabelOf(block),
        hasMatch: devItems.some(match),
        explicit: true,
        match,
      };
    }
    const ref = devItems[0];
    if (ref?.excitationGroupID) {
      const targetExID = ref.excitationGroupID;
      const match = (e) => e.excitationGroupID === targetExID;
      return {
        excitationGroupID: targetExID,
        currentMA: Number.isFinite(ref.currentMA) ? ref.currentMA : undefined,
        frequencyHz: Number.isFinite(ref.frequencyHz) ? ref.frequencyHz : null,
        label: excitationLabelOf(ref),
        hasMatch: true,
        explicit: false,
        match,
      };
    }
    if (ref && Number.isFinite(ref.currentMA)) {
      const targetI = ref.currentMA;
      const targetF = Number.isFinite(ref.frequencyHz) ? ref.frequencyHz : null;
      const match = (e) => excitationMatches(e, targetI, targetF);
      return {
        currentMA: targetI,
        frequencyHz: targetF,
        label: excitationLabelOf(ref),
        hasMatch: true,
        explicit: false,
        match,
      };
    }
    return { label: "", hasMatch: false, explicit: false, match: () => false };
  }

  function resolveVtMode(sample, dev) {
    const devLoops = (sample.loops ?? []).filter((l) => l.device === dev);
    const ex = resolveTempExcitation(sample, dev, devLoops);
    const loops = devLoops.filter(ex.match);
    const hasVt1 = new Set(loops.filter((l) => l.harmonic === 1 && Number.isFinite(l.temperatureK) && Number.isFinite(l.deltaR)).map((l) => l.temperatureK)).size >= 2;
    const hasVt3 = new Set(loops.filter((l) => l.harmonic === 3 && Number.isFinite(l.temperatureK) && Number.isFinite(l.deltaR)).map((l) => l.temperatureK)).size >= 2;
    const hasVtHc = new Set(loops.filter((l) => Number.isFinite(l.temperatureK) && Number.isFinite(l.hcT)).map((l) => l.temperatureK)).size >= 2;
    const availability = { "1w": hasVt1, "3w": hasVt3, hc: hasVtHc };
    const activeVtMode = availability[openState.vtMode]
      ? openState.vtMode
      : (["1w", "3w", "hc"].find((k) => availability[k]) ?? null);
    return { hasVt1, hasVt3, hasVtHc, activeVtMode };
  }

  function vtPoints(sample, dev, mode) {
    const byTemp = new Map();
    const devLoops = (sample.loops ?? []).filter((l) => l.device === dev);
    const ex = resolveTempExcitation(sample, dev, devLoops);
    const loops = devLoops.filter(ex.match);
    if (mode === "hc") {
      loops.filter((l) => Number.isFinite(l.temperatureK) && Number.isFinite(l.hcT)).sort(newestFirst).forEach((l) => {
        const cur = byTemp.get(l.temperatureK);
        if (!cur || (l.harmonic === 1 && cur.harmonic !== 1)) byTemp.set(l.temperatureK, l);
      });
      const raw = [...byTemp.values()].sort((a, b) => a.temperatureK - b.temperatureK);
      const maxAbs = Math.max(0, ...raw.map((l) => Math.abs(l.hcT)));
      const useMt = maxAbs > 0 && maxAbs < 1;
      const factor = useMt ? 1000 : 1;
      return { pts: raw.map((l) => ({ temperatureK: l.temperatureK, value: l.hcT * factor })), label: `Hc (${useMt ? "mT" : "T"})` };
    }
    const targetH = mode === "3w" ? 3 : 1;
    loops.filter((l) => l.harmonic === targetH && Number.isFinite(l.temperatureK) && Number.isFinite(l.deltaR)).sort(newestFirst).forEach((l) => {
      if (!byTemp.has(l.temperatureK)) byTemp.set(l.temperatureK, l);
    });
    const raw = [...byTemp.values()].sort((a, b) => a.temperatureK - b.temperatureK);
    const unit = raw[0]?.unit ?? "Ω";
    return { pts: raw.map((l) => ({ temperatureK: l.temperatureK, value: l.deltaR })), label: `${targetH}ω R_AHE (${unit})` };
  }

  async function fillOpenedFigures(card, sample) {
    const cf = CF();
    const curves = await recorded.curvesOf(sample.uid).catch(() => null);
    if (!card.isConnected || card.dataset.open === undefined) return;
    const setFig = (id, res, title) => {
      const el = card.querySelector(`[data-fig-id="${id}"]`);
      if (!el) return;
      const box = el.querySelector(".ov-fig-box");
      if (!cf) { box.innerHTML = `<div class="ov-fig-placeholder">${escapeHtml(id)}</div>`; return; }
      if (!curves) { box.innerHTML = `<div class="ov-fig-placeholder">Curves could not be loaded.</div>`; return; }
      if (!res || !res.svg) { figData.delete(box); delete box.dataset.empty; box.removeAttribute("aria-disabled"); el.hidden = true; return; }
      delete box.dataset.empty;
      box.removeAttribute("aria-disabled");
      el.hidden = false;
      box.innerHTML = res.svg;
      const figTitle = title || el.querySelector("h3, h4, .ov-fig-slot-label")?.textContent?.trim() || id;
      figData.set(box, { title: `${sample.name} · ${figTitle}`, svg: res.svg, caption: res.caption || "", drillTest: el.dataset.drillTest || "", sampleUid: sample.uid });
    };
    const setFigEmpty = (id, message) => {
      const el = card.querySelector(`[data-fig-id="${id}"]`);
      if (!el) return;
      const box = el.querySelector(".ov-fig-box");
      figData.delete(box);
      box.dataset.empty = "true";
      box.setAttribute("aria-disabled", "true");
      el.hidden = false;
      box.innerHTML = `<div class="ov-fig-placeholder ov-fig-empty">${escapeHtml(message)}</div>`;
    };

    const series = sample.series ?? [];
    const angSec = card.querySelector(".ov-angle-sec");
    if (angSec) {
      const block = preferredBlock(sample);
      if (block) {
        const subset = series.filter((e) => {
          if (!e.harmonic) return false;
          if (block.groupID) return e.conditionGroupID === block.groupID;
          return e.temperatureK === block.temperatureK && e.currentMA === block.currentMA && (e.frequencyHz ?? null) === (block.frequencyHz ?? null);
        });
        [1, 2, 3].forEach((h) => {
          const newestIDs = new Set((block.harmonics[h]?.angles ?? []).map(({ loops: [l] }) => l?.id).filter(Boolean));
          const allH = subset.filter((e) => e.harmonic === h);
          const matching = newestIDs.size ? allH.filter((e) => newestIDs.has(e.id)) : [];
          const chosen = matching.length ? matching : allH;
          setFig(`ang-${h}`, cf ? cf.renderFigure({ type: "harmonicsByAngle", entries: chosen, curves: curves || {}, options: { size: "full", panelWidth: 280, height: 220 } }) : null, `${h}ω (${draw.SIGNAL[h]})`);
        });
        const availableAngH = [1, 2, 3].filter((h) => (block.harmonics[h]?.angles?.length ?? 0) >= 3);
        const activeAngH = availableAngH.includes(openState.angHarmonic) ? openState.angHarmonic : (availableAngH[0] ?? null);
        if (activeAngH) {
          const pts = block.harmonics[activeAngH].angles
            .filter(({ loops: [l] }) => l && Number.isFinite(l.deltaR))
            .map(({ angle, loops: [l] }) => ({ angle, value: l.deltaR }));
          const unit = block.harmonics[activeAngH].unit ?? "Ω";
          setFig("ang-dep", cf ? cf.renderFigure({ type: "angleDependence", points: pts, options: { harmonic: activeAngH, unit, infer: openState.inferPetals, size: "full", height: 220 } }) : null, `Angular dependence (${activeAngH}ω)`);
        }
      }
    }

    const tempSec = card.querySelector(".ov-temp-sec");
    if (tempSec) {
      const dev = tempSec.dataset.device;
      const lockin = series.filter((e) => e.harmonic && e.device === dev && Number.isFinite(e.temperatureK));
      const bridge = series.filter((e) => e.test === "AHE" && e.component == null && e.device === dev && Number.isFinite(e.temperatureK));
      let activeExLabel = "";
      if (lockin.length) {
        const ex = resolveTempExcitation(sample, dev, lockin);
        const byHarmTemp = new Map();
        lockin.filter(ex.match).sort(newestFirst).forEach((e) => {
          const k = `${e.harmonic}|${e.temperatureK}`;
          if (!byHarmTemp.has(k)) byHarmTemp.set(k, e);
        });
        const tempEntries = [...byHarmTemp.values()];
        const sampleEntry = tempEntries[0];
        const exLabel = sampleEntry ? excitationLabelOf(sampleEntry) : ex.label;
        activeExLabel = exLabel;
        const condText = exLabel ? ` at ${exLabel}` : "";
        if (!tempEntries.length) {
          setFigEmpty("temp-stack", `Not measured for Device ${dev}${condText}. Switch device or condition.`);
        } else {
          const tempOpts = ex.excitationGroupID
            ? { device: dev, excitationGroupID: ex.excitationGroupID, size: "full", panelWidth: 280 }
            : { device: dev, currentMA: ex.currentMA, frequencyHz: ex.frequencyHz ?? null, size: "full", panelWidth: 280 };
          const stackTitle = exLabel ? `Temperature evolution — ${dev} (${exLabel})` : `Temperature evolution — ${dev}`;
          const stackRes = cf ? cf.renderFigure({ type: "harmonicsByTemperature", entries: tempEntries, curves: curves || {}, options: tempOpts }) : null;
          if (cf && curves && !stackRes?.svg) {
            setFigEmpty("temp-stack", `No available data for Device ${dev}${condText}. Switch device or condition.`);
          } else {
            setFig("temp-stack", stackRes, stackTitle);
          }
        }
      } else {
        setFig("temp-stack", cf ? cf.renderFigure({ type: "ahe", entries: bridge, curves: curves || {}, options: { size: "full" } }) : null, `Temperature evolution — ${dev}`);
      }
      const vtDevLoops = (sample.loops ?? []).filter((l) => l.device === dev);
      const vtEx = resolveTempExcitation(sample, dev, vtDevLoops);
      const vtExLabel = activeExLabel || vtEx.label || "";
      const vtCondText = vtExLabel ? ` at ${vtExLabel}` : "";
      const { activeVtMode } = resolveVtMode(sample, dev);
      if (activeVtMode) {
        const { pts, label } = vtPoints(sample, dev, activeVtMode);
        if (pts.length >= 2) {
          const vtTitle = vtExLabel ? `${label} — ${dev} (${vtExLabel})` : `${label} — ${dev}`;
          setFig("temp-vt", cf ? cf.renderFigure({ type: "valueVsTemperature", points: pts, options: { label, size: "full", height: 240 } }) : null, vtTitle);
        } else {
          setFigEmpty("temp-vt", `Fewer than 2 temperatures for Device ${dev}${vtCondText}. Switch device or condition.`);
        }
      } else if (card.querySelector(`[data-fig-id="temp-vt"]`)) {
        const msg = vtEx.hasMatch
          ? `Fewer than 2 temperatures for Device ${dev}${vtCondText}. Switch device or condition.`
          : `Not measured for Device ${dev}${vtCondText}. Switch device or condition.`;
        setFigEmpty("temp-vt", msg);
      }
    }

    setFig("rt", cf ? cf.renderFigure({ type: "rt", entries: series.filter((e) => e.test === "RT"), curves: curves || {}, options: { size: "full", height: 240 } }) : null, "R–T overlay");
    const mrEl = card.querySelector(`[data-fig-id="mr"]`);
    const mrCh = mrEl?.dataset.mrChannel || "";
    const mrRaw = series.filter((e) => e.test === "MR" && (!mrCh || e.signal === mrCh));
    const mrByTemp = new Map();
    mrRaw.forEach((e) => {
      const k = Number.isFinite(e.temperatureK) ? e.temperatureK : e.id;
      if (!mrByTemp.has(k)) mrByTemp.set(k, e);
    });
    setFig("mr", cf ? cf.renderFigure({ type: "mr", entries: [...mrByTemp.values()], curves: curves || {}, options: { size: "full" } }) : null, "MR (%) stacked");
    const rotEl = card.querySelector(`[data-fig-id="rot"]`);
    const rotPlane = rotEl?.dataset.rotPlane || undefined;
    const rotRes = cf ? cf.renderFigure({ type: "rotation", entries: series.filter((e) => e.test === "rotation"), curves: curves || {}, options: { size: "full", layout: "vertical", plane: rotPlane } }) : null;
    if (rotEl && rotRes) {
      const subSpan = rotEl.querySelector(".ov-fig-tile-head > span");
      if (subSpan && rotRes.conditionText) subSpan.textContent = rotRes.conditionText;
    }
    setFig("rot", rotRes, `${rotRes?.plane ?? rotPlane ?? "XY"} Rotation${rotRes?.conditionText ? ` · ${rotRes.conditionText}` : ""}`);
    const ivEntry = series.find((e) => e.test === "IV" && curves && curves[e.id]);
    setFig("iv", cf && ivEntry ? cf.renderFigure({ type: "iv", curve: curves[ivEntry.id], options: { xUnit: "mA", yUnit: "V", fit: ivEntry.ivFit ?? null, size: "full", height: 240 } }) : null, "I–V linear fit");

    const afmTile = card.querySelector(`[data-fig-id="map-afm"] .ov-fig-box`);
    const rsmTile = card.querySelector(`[data-fig-id="map-rsm"] .ov-fig-box`);
    if (afmTile || rsmTile) {
      const plots = await recorded.plotsOf(sample.uid).catch(() => null);
      if (!card.isConnected || card.dataset.open === undefined) return;
      if (afmTile && plots) {
        const p = onePerFile(plots, "AFM")[0];
        if (p) {
          const imgHtml = `<img src="${escapeHtml(recorded.ROOT + p.image)}" alt="AFM surface map" />`;
          afmTile.innerHTML = imgHtml;
          figData.set(afmTile, { title: `${sample.name} · AFM surface map`, imgSrc: recorded.ROOT + p.image, caption: p.file || "", drillTest: "AFM", sampleUid: sample.uid });
        }
      }
      if (rsmTile && plots) {
        const p = onePerFile(plots, "RSM")[0];
        if (p) {
          const imgHtml = `<img src="${escapeHtml(recorded.ROOT + p.image)}" alt="RSM map" />`;
          rsmTile.innerHTML = imgHtml;
          figData.set(rsmTile, { title: `${sample.name} · RSM map`, imgSrc: recorded.ROOT + p.image, caption: p.file || "", drillTest: "RSM", sampleUid: sample.uid });
        }
      }
    }
  }

  function openFigLightbox(info, card) {
    const dlg = byId("ov-fig-lightbox");
    if (!dlg || !info) return;
    const media = info.svg ? info.svg : `<img src="${escapeHtml(info.imgSrc)}" alt="${escapeHtml(info.title)}" />`;
    dlg.innerHTML = `
      <header>
        <h2 id="ov-fig-lightbox-title">${escapeHtml(info.title)}</h2>
        <div class="ov-fig-lightbox-actions">
          ${info.drillTest ? `<button type="button" class="ov-fig-lb-raw">View recorded plots</button>` : ""}
          <button type="button" class="ov-fig-lb-close" aria-label="Close">✕</button>
        </div>
      </header>
      <div class="ov-fig-lightbox-body">${media}</div>
      ${info.caption ? `<p class="ov-fig-lightbox-caption">${escapeHtml(info.caption)}</p>` : ""}`;
    if (!dlg.open) dlg.showModal();
    dlg.querySelector(".ov-fig-lb-close")?.addEventListener("click", () => dlg.close(), { once: true });
    dlg.querySelector(".ov-fig-lb-raw")?.addEventListener("click", () => {
      dlg.close();
      if (info.drillTest && info.sampleUid) recorded.choose(info.sampleUid, info.drillTest);
      openState.raw = true;
      card?.querySelector(".ov-drawer-raw")?.setAttribute("aria-expanded", "true");
      syncDetailVisibility(card);
      card?.querySelector(".raw-plots, .charts-panel")?.scrollIntoView({ block: "nearest" });
    }, { once: true });
  }

  function stepOpenSample(delta) {
    if (!openKey) return;
    const visible = [...list.querySelectorAll(".ov-card:not([hidden])")];
    const idx = visible.findIndex((c) => samples.find((s) => s.uid === c.dataset.uid)?.id === openKey);
    const next = visible[idx + delta];
    if (!next) return;
    const nextSample = samples.find((s) => s.uid === next.dataset.uid);
    if (!nextSample) return;
    selectSample(nextSample.id);
    next.scrollIntoView({ block: "nearest" });
  }

  const reasonsHtml = (items) => items.map(({ loop, reasons }) => `<li>${escapeHtml(loop.file)}: ${escapeHtml(reasons.join(", "))}</li>`).join("");

  function renderCard(sample) {
    const card = cards.get(sample.uid);
    const opened = card.dataset.open !== undefined;
    const detail = card.querySelector(".ov-detail");
    card.querySelectorAll(".ov-block, .ov-strip, .ov-scan-combined").forEach((el) => near.unobserve(el));

    const inside = document.createElement("div");
    let blocks = [];
    if (opened) {
      const rawSample = liveSamples().find((s) => s.id === sample.id);
      const noteCount = (rawSample?.notes ? 1 : 0) + (rawSample?.results && !Array.isArray(rawSample.results) ? Object.keys(rawSample.results).length : 0);
      const gLine = growthLine(sample);
      const html = openedBodyHtml(sample);
      inside.innerHTML = `
        <header class="ov-open-header">
          <div class="ov-open-left">
            ${stars.html(sample.uid)}
            <h2 class="ov-open-id">${escapeHtml(sample.name)}</h2>
            ${flagTagsHtml(sample)}
            ${gLine ? `<span class="ov-open-sep"></span><p class="ov-growth-line" title="${escapeHtml(gLine)}">${escapeHtml(gLine)}</p>` : ""}
          </div>
          <div class="ov-open-right">
            <div class="ov-open-actions">
              <button type="button" class="ov-drawer-notes" aria-expanded="${openState.details}">Growth details &amp; Notes${noteCount ? `<span class="ov-count-pill">${noteCount}</span>` : ""}</button>
              <button type="button" class="ov-drawer-raw" aria-expanded="${openState.raw}">Recorded plots</button>
              ${moreMenuHtml(sample)}
            </div>
            <div class="ov-stepper" role="group" aria-label="Step sample">
              <button type="button" class="ov-step-prev" title="Previous sample (←)">‹</button>
              <button type="button" class="ov-step-next" title="Next sample (→)">›</button>
            </div>
            <button type="button" class="ov-toggle" aria-expanded="true">× Close</button>
          </div>
        </header>
        ${stars.problemHtml(sample.uid)}
        ${html}
        ${sample.unplaced.length ? `<details class="ov-lost"><summary>${sample.unplaced.length} not placed</summary><ul>${reasonsHtml(sample.unplaced)}</ul></details>` : ""}`;
    } else if (choice.view === "list") {
      inside.innerHTML = listRowHtml(sample);
    } else if (choice.test === "AHE") {
      const scan = scanAheHtml(sample);
      blocks = scan.blocks;
      inside.innerHTML = scan.html;
    } else {
      inside.innerHTML = scanOtherTestHtml(sample, choice.test);
    }

    card.style.setProperty("--ov-pictures", inside.querySelectorAll(".ov-picture").length || 1);
    [...card.children].forEach((child) => { if (child !== detail) child.remove(); });
    if (detail) detail.before(...inside.children);
    else card.append(...inside.children);

    if (opened) {
      syncDetailVisibility(card);
      void fillOpenedFigures(card, sample);
      card.querySelectorAll(".ov-block").forEach((element) => {
        const match = sample.blocks.find((b) => blockKeyOf(b) === element.dataset.blockKey);
        if (match) { drawn.set(element, { sample, block: match, card, opened: true }); near.observe(element); }
      });
    } else {
      card.querySelectorAll(".ov-block").forEach((element, at) => {
        drawn.set(element, { sample, block: blocks[at], card, opened: false });
        near.observe(element);
      });
    }
    card.querySelectorAll(".ov-strip").forEach((element) => { drawn.set(element, { sample, test: element.dataset.test }); near.observe(element); });
    card.querySelectorAll(".ov-scan-combined").forEach((element) => { drawn.set(element, { sample, test: element.dataset.test }); near.observe(element); });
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

  // MARK: lazy drawing

  async function fillBlock(element) {
    const { sample, block, card } = drawn.get(element);
    const curves = await recorded.curvesOf(sample.uid).catch(() => null);
    if (!element.isConnected || element.dataset.near === undefined) return;
    element.querySelectorAll(".ov-box:not(.ov-none)").forEach((box) => {
      if (!curves) { box.innerHTML = `<span class="ov-failed">The curves could not be loaded.</span>`; return; }
      const { svg, note } = draw.loops(block.harmonics[box.closest(".ov-panel").dataset.harmonic], curves, false);
      box.innerHTML = svg;
      if (box.nextElementSibling?.classList.contains("ov-scale")) box.nextElementSibling.textContent = note;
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
      box.innerHTML = `<i><img src="${escapeHtml(recorded.ROOT + plot.image)}" alt="" /></i><span>${escapeHtml(caption)}</span>`;
    });
    drawn.get(element).plots = shown;
  }

  async function fillScanCombined(element) {
    const { sample, test } = drawn.get(element);
    const cf = CF();
    const curves = await recorded.curvesOf(sample.uid).catch(() => null);
    if (!element.isConnected || element.dataset.near === undefined) return;
    const entries = (sample.series ?? []).filter((e) => e.test === test);
    if (test === "rotation") {
      const rxxBox = element.querySelector('[data-rot-panel="rxx"] .ov-fig-box');
      const rxyBox = element.querySelector('[data-rot-panel="rxy"] .ov-fig-box');
      const foot = element.querySelector(".ov-scan-rot-foot");
      if (!cf || !curves) {
        [rxxBox, rxyBox].forEach((b) => { if (b) b.innerHTML = `<div class="ov-fig-placeholder">Curves could not be loaded.</div>`; });
        return;
      }
      const res = cf.renderFigure({
        type: "rotation",
        entries,
        curves,
        options: { size: "small", layout: "horizontal", width: 200, panelHeight: 150, plane: activePlane || undefined },
      });
      const fillPanel = (box, svg, label) => {
        if (!box) return;
        if (svg) {
          box.classList.remove("ov-none");
          box.innerHTML = svg;
        } else {
          box.classList.add("ov-none");
          box.innerHTML = `No ${label}`;
        }
      };
      fillPanel(rxxBox, res?.panelSvgs?.rxx, "Rxx");
      fillPanel(rxyBox, res?.panelSvgs?.rxy, "Rxy");
      if (foot) {
        const meta = [];
        if (res?.plane && (res.plane !== "XY" || availablePlanes.length >= 2)) meta.push(res.plane);
        if (res?.conditionText) meta.push(res.conditionText);
        const multiTemp = res?.mode === "temperature" && /K–/.test(res?.conditionText ?? "");
        const modeText = res?.mode === "device" ? "by device" : res?.mode === "field" ? "by field" : multiTemp ? "by T" : "";
        foot.innerHTML = `<span>${escapeHtml(meta.join(" · ") || "—")}</span>${modeText ? `<span>${escapeHtml(modeText)}</span>` : ""}`;
      }
      return;
    }
    const box = element.querySelector(".ov-fig-box");
    if (!cf || !curves) { box.innerHTML = `<div class="ov-fig-placeholder">Curves could not be loaded.</div>`; return; }
    let res = null;
    if (test === "RT") res = cf.renderFigure({ type: "rt", entries, curves, options: { size: "small", width: 360, height: 260 } });
    else if (test === "MR") res = cf.renderFigure({ type: "mr", entries, curves, options: { size: "small", width: 360, height: 260 } });
    else if (test === "IV") {
      const ivEntry = entries.find((e) => curves[e.id]);
      if (ivEntry) res = cf.renderFigure({ type: "iv", curve: curves[ivEntry.id], options: { size: "small", width: 360, height: 260, fit: ivEntry.ivFit ?? null } });
    }
    box.innerHTML = res?.svg ? res.svg : `<div class="ov-fig-placeholder">No ${escapeHtml(testOf(test).name)} curves</div>`;
  }

  function clear(element) {
    delete element.dataset.near;
    element.querySelectorAll(".ov-box:not(.ov-none), .ov-picture i").forEach((box) => { box.textContent = ""; });
  }

  function fill(element) {
    element.dataset.near = "";
    if (element.matches(".ov-strip")) void fillStrip(element);
    else if (element.matches(".ov-scan-combined")) void fillScanCombined(element);
    else void fillBlock(element);
  }
  const near = new IntersectionObserver((changes) => changes.forEach(({ target, isIntersecting }) => {
    if (isIntersecting) fill(target);
    else if (target.dataset.near !== undefined) clear(target);
  }), { rootMargin: "700px 0px" });

  // MARK: filtering, ordering, and controls (cascading contextual subset)

  function matchesBaseFilters(sample, applyMeasuredOnly, exclude = {}) {
    if (!choice.showPaused && stars.isPaused(sample.uid)) return false;
    if (applyMeasuredOnly && !isMeasured(sample)) return false;
    if (!exclude.material && choice.material !== "all" && (sample.growthFields.material?.value ?? "") !== choice.material) return false;
    if (!exclude.orientation && choice.orientation !== "all" && sample.subInfo.orientation !== choice.orientation) return false;
    if (choice.starred && !stars.has(sample.uid)) return false;
    if (choice.needAngles && !stars.needsAngles(sample.uid)) return false;
    if (choice.minAngles > 0 && sampleCoverage(sample).angles < choice.minAngles) return false;
    return true;
  }

  function matchingBase(exclude = {}) {
    const found = new Set(filteredSamples().map(({ id }) => id));
    const applyMeasuredOnly = choice.measuredOnly && samples.some(isMeasured);
    return samples.filter((s) => found.has(s.id) && matchesBaseFilters(s, applyMeasuredOnly, exclude));
  }

  function sampleRotationPlanes(sample) {
    const rot = (sample.series ?? []).filter((e) => e.test === "rotation");
    const withGeom = rot.filter((e) => e.geometry === "rxx" || e.geometry === "rxy");
    const target = withGeom.length ? withGeom : rot;
    const cf = CF();
    if (cf?.rotationPlanes) return cf.rotationPlanes(target);
    const planes = new Set(target.map((e) => {
      const raw = typeof e.plane === "string" ? e.plane.trim().toUpperCase() : "";
      if (["XY", "YZ", "XZ"].includes(raw)) return raw;
      const m = /(?<![a-z0-9])(xy|yz|xz)(?![a-z0-9])/i.exec(String(e.file ?? "").replace(/_/g, " "));
      return m ? m[1].toUpperCase() : "XY";
    }));
    return ["XY", "YZ", "XZ"].filter((p) => planes.has(p));
  }

  function computeActivePlane(pool) {
    const present = new Set(pool.flatMap((s) => sampleRotationPlanes(s)));
    availablePlanes = ["XY", "YZ", "XZ"].filter((p) => present.has(p));
    if (choice.plane && availablePlanes.includes(choice.plane)) {
      activePlane = choice.plane;
    } else {
      activePlane = availablePlanes[0] ?? null;
    }
  }

  function hasScanData(sample) {
    if (choice.test === "AHE") {
      return (sample.blocks ?? []).length > 0;
    }
    if (!sample.tests?.[choice.test]) return false;
    if (choice.test === "rotation" && availablePlanes.length >= 2 && activePlane) {
      return sampleRotationPlanes(sample).includes(activePlane);
    }
    return true;
  }

  function arrange() {
    if (!cards.size) return;
    const baseSet = new Set(matchingBase({}).map((s) => s.uid));
    const baseCount = baseSet.size;
    const inScan = choice.view === "scan";
    let count = 0;
    const sorted = order(samples, choice.sort).map((sample) => {
      const card = cards.get(sample.uid);
      const isOpen = sample.id === openKey;
      const visible = isOpen || (baseSet.has(sample.uid) && (!inScan || hasScanData(sample)));
      card.hidden = !visible;
      if (visible && baseSet.has(sample.uid)) count += 1;
      return card;
    });
    if (sorted.some((card, at) => list.children[at] !== card)) list.append(...sorted);
    if (inScan) {
      const label = choice.test === "rotation" && availablePlanes.length >= 2 && activePlane
        ? `${activePlane} Rotation`
        : testOf(choice.test).name;
      byId("ov-count").textContent = `${count} / ${baseCount} samples with ${label}`;
    } else {
      byId("ov-count").textContent = `${count} samples`;
    }
    list.classList.toggle("ov-view-list", choice.view === "list");
    list.classList.toggle("ov-view-scan", choice.view === "scan");
    renderListHead();
  }

  function populateDynamicFacets() {
    const matPool = matchingBase({ material: true, orientation: true });
    const mats = [...new Set(matPool.map((s) => s.growthFields.material?.value).filter(Boolean))].sort();
    const matSelect = byId("ov-material");
    matSelect.innerHTML = `<option value="all">All materials</option>` + mats.map((m) => `<option value="${escapeHtml(m)}">${escapeHtml(m)}</option>`).join("");
    if (choice.material !== "all" && !mats.includes(choice.material)) choice.material = "all";
    matSelect.value = choice.material;

    const orientPool = matchingBase({ orientation: true });
    const orientCounts = new Map();
    orientPool.forEach((s) => {
      const o = s.subInfo.orientation;
      if (o) orientCounts.set(o, (orientCounts.get(o) ?? 0) + 1);
    });
    const orients = [...orientCounts.entries()].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0])).map(([o]) => o);
    if (choice.orientation !== "all" && !orients.includes(choice.orientation)) choice.orientation = "all";
    byId("ov-orientations").innerHTML = [`<button type="button" data-orientation="all" aria-pressed="${choice.orientation === "all"}">All</button>`]
      .concat(orients.map((o) => `<button type="button" data-orientation="${escapeHtml(o)}" aria-pressed="${choice.orientation === o}">${escapeHtml(o)}</button>`))
      .join("");
  }

  function activeFilterCount() {
    let n = 0;
    if (choice.material !== "all") n += 1;
    if (choice.orientation !== "all") n += 1;
    if (choice.sort !== "newest") n += 1;
    if (!choice.measuredOnly) n += 1;
    if (choice.starred) n += 1;
    if (choice.needAngles) n += 1;
    if (choice.showPaused) n += 1;
    if (choice.minAngles > 0) n += 1;
    if (state.filters.series !== "all") n += 1;
    if (state.filters.batch !== "all") n += 1;
    if (state.filters.assetGroup !== "all") n += 1;
    if (state.filters.chartsOnly) n += 1;
    return n;
  }

  function renderControls() {
    document.querySelectorAll("#library-mode-tabs button").forEach((button) => {
      button.setAttribute("aria-pressed", String(button.dataset.view === choice.view));
    });
    populateDynamicFacets();
    byId("ov-sort").value = choice.sort;
    byId("ov-measured-only").checked = choice.measuredOnly;
    byId("ov-starred").checked = choice.starred;
    byId("ov-need-angles").checked = choice.needAngles;
    byId("ov-show-paused").checked = choice.showPaused;
    byId("ov-angle-filter").value = String(choice.minAngles);
    const filterCount = activeFilterCount();
    byId("ov-filters-toggle").textContent = filterCount ? `Filter (${filterCount}) ▾` : "Filter ▾";

    const scanBar = byId("ov-scan-bar");
    const showScan = choice.view === "scan";
    scanBar.hidden = !showScan;
    if (showScan) {
      const pool = matchingBase({});
      const counts = {};
      pool.forEach((sample) => Object.keys(sample.tests ?? {}).forEach((key) => { counts[key] = (counts[key] ?? 0) + 1; }));
      const presentTests = [...FIXED_TESTS, ...Object.keys(counts).filter((k) => !FIXED_TESTS.includes(k))]
        .filter((k) => (counts[k] ?? 0) > 0);
      if (presentTests.length && !presentTests.includes(choice.test)) choice.test = presentTests[0];
      byId("ov-tests").innerHTML = presentTests.map((key) => {
        const info = testOf(key);
        return `<button type="button" data-test="${escapeHtml(key)}" title="${escapeHtml(info.sweep)}" aria-pressed="${key === choice.test}">${escapeHtml(info.name)} <span class="ov-temp-cov">${counts[key]}</span></button>`;
      }).join("");
      const planeTabs = byId("ov-plane-tabs");
      const unitNote = byId("ov-unit-note");
      unitNote.hidden = !(choice.test === "AHE" && pool.some((s) => (s.blocks ?? []).length > 0));
      if (choice.test === "rotation") {
        computeActivePlane(pool);
        if (availablePlanes.length >= 2) {
          const rotSamples = pool.filter((s) => sampleRotationPlanes(s).length > 0);
          planeTabs.hidden = false;
          planeTabs.innerHTML = availablePlanes.map((p) => {
            const cov = rotSamples.filter((s) => sampleRotationPlanes(s).includes(p)).length;
            return `<button type="button" data-plane="${p}" aria-pressed="${p === activePlane}">${p} <span class="ov-temp-cov">${cov}</span></button>`;
          }).join("");
        } else {
          planeTabs.hidden = true;
          planeTabs.innerHTML = "";
        }
      } else {
        availablePlanes = [];
        activePlane = null;
        planeTabs.hidden = true;
        planeTabs.innerHTML = "";
      }
    }
    byId("ov-unplaced").hidden = !byId("ov-unplaced").innerHTML;
    renderListHead();
  }

  function renderClosedCards() {
    samples.forEach((sample) => { if (cards.get(sample.uid).dataset.open === undefined) renderCard(sample); });
  }

  // MARK: opening in place

  function placePanels(card) {
    const panels = [".charts-panel", ".metadata-panel"].map((name) => document.querySelector(name));
    document.querySelector(".ov-detail")?.remove();
    if (card) {
      const detail = document.createElement("div");
      detail.className = "ov-detail";
      detail.append(...panels);
      card.append(detail);
    } else detailDock.append(...panels);
  }

  function syncOpen() {
    const key = state.selectedKey;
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
    openState = { details: false, raw: nextOpenRaw, blockKey: "", deviceKey: "", mrChannel: "", rotPlane: "", angHarmonic: null, inferPetals: false, vtMode: "1w" };
    nextOpenRaw = false;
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
    const before = card.getBoundingClientRect().top;
    if (test) recorded.choose(sample.uid, test);
    if (openKey === sample.id && !test) closeSample();
    else {
      nextOpenRaw = Boolean(test);
      selectSample(sample.id);
      if (test) {
        openState.raw = true;
        card.querySelector(".ov-drawer-raw")?.setAttribute("aria-expanded", "true");
        syncDetailVisibility(card);
      }
    }
    window.scrollBy(0, card.getBoundingClientRect().top - before);
    card.querySelector(".ov-toggle")?.focus({ preventScroll: true });
    if (test) card.querySelector(".raw-plots, .charts-panel")?.scrollIntoView({ block: "nearest" });
  }

  function showView(view) {
    if (view !== "list" && view !== "scan") return;
    const changed = choice.view !== view;
    choose({ view });
    if (changed) renderClosedCards();
    renderSampleList();
  }

  // MARK: new data, trashed link notice, and unplaced loops

  function markSeen(which) {
    seen = { ...seen, ...Object.fromEntries(which.map((sample) => [sample.uid, sample.stamp])) };
    keep(SEEN, seen);
    showNew();
  }
  function showNew() {
    const fresh = samples.filter((sample) => sample.stamp && sample.stamp !== seen[sample.uid]).length;
    byId("ov-seen").hidden = !fresh;
    byId("ov-seen").textContent = `${fresh} new`;
  }

  function showTrashedNotice() {
    const box = byId("ov-trashed-notice");
    const trashed = state.trashedLinkSample;
    box.hidden = !trashed;
    if (!trashed) { box.innerHTML = ""; return; }
    box.innerHTML = `<strong>${escapeHtml(trashed.displayName || trashed.id)}</strong> is in the Trash and hidden from the Library. Restore it in SpinLab to view it here. <a href="./index.html?view=library">Back to Library</a>`;
  }

  function listUnplaced() {
    const all = samples.flatMap((sample) => sample.unplaced.map((item) => ({ ...item, sample })));
    const reasons = new Map();
    all.forEach((item) => { const key = item.reasons.join(", "); reasons.set(key, [...(reasons.get(key) ?? []), item]); });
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

  async function load() {
    const library = state.library;
    const live = liveSamples();
    published = library;
    let overview = { samples: [] }, problem = "";
    if (live.some((sample) => sample.rawPlotCount)) {
      try { overview = await recorded.overview(); } catch { problem = "The recorded data could not be loaded."; }
    }
    if (published !== library) return;
    const data = new Map(overview.samples.map((sample) => [sample.uid, sample]));
    placePanels(null);
    openKey = null;
    samples = build(live.map((sample) => {
      const uid = sample.sampleUID ?? sample.id;
      const ov = data.get(uid);
      return {
        loops: [], series: [], tests: {}, newest: "", stamp: "", ...ov,
        uid, id: sample.id, name: sample.displayName || sample.id,
        rawPlotCount: sample.rawPlotCount ?? 0,
        subInfo: substrateInfo(sample),
        growthFields: extractGrowthFields(sample, library.growth),
      };
    }));
    byId("ov-problem").hidden = !problem;
    byId("ov-problem").textContent = problem;
    stars.start({ libraryId: library.libraryId, samples: overview.samples, librarySamples: live }, flagChanged);
    cardTemp = new Map();
    if (!seen && !problem) markSeen(samples);
    seen ??= {};
    list.textContent = "";
    cards = new Map(samples.map((sample) => {
      const card = document.createElement("article");
      card.className = "ov-card";
      card.dataset.uid = sample.uid;
      return [sample.uid, card];
    }));
    populateDynamicFacets();
    renderControls();
    samples.forEach(renderCard);
    listUnplaced();
    showTrashedNotice();
    if (!problem) showNew();
    renderSampleList();
    if (openKey) cards.get(samples.find(({ id }) => id === openKey).uid).scrollIntoView();
  }

  function flagChanged(uid) {
    const sample = samples.find((s) => s.uid === uid);
    if (!sample) return;
    renderControls();
    renderCard(sample);
    arrange();
  }

  function closeMenus() {
    if (!openMenuUid) return;
    openMenuUid = null;
    document.querySelectorAll(".ov-more-menu:not([hidden])").forEach((m) => { m.hidden = true; });
    document.querySelectorAll(".ov-more-btn[aria-expanded='true']").forEach((b) => b.setAttribute("aria-expanded", "false"));
  }

  // MARK: events

  function attach() {
    list.addEventListener("click", (event) => {
      const card = event.target.closest(".ov-card");
      if (!card || event.target.closest(".ov-detail")) return;
      const sample = samples.find(({ uid }) => uid === card.dataset.uid), on = (selector) => event.target.closest(selector);
      if (on(".ov-star")) { closeMenus(); return void stars.toggle(sample); }
      const flagBtn = on(".ov-more-menu [data-flag]");
      if (flagBtn) {
        const flag = flagBtn.dataset.flag;
        closeMenus();
        void stars.toggleFlag(sample, flag);
        return;
      }
      if (on(".ov-more-btn")) {
        event.stopPropagation();
        const wasOpen = openMenuUid === sample.uid;
        closeMenus();
        if (!wasOpen) {
          openMenuUid = sample.uid;
          on(".ov-more-btn").setAttribute("aria-expanded", "true");
          card.querySelector(".ov-more-menu").hidden = false;
        }
        return;
      }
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
      if (on(".ov-step-prev")) return stepOpenSample(-1);
      if (on(".ov-step-next")) return stepOpenSample(1);
      const angHBtn = on(".ov-ang-harmonic-btn");
      if (angHBtn) {
        openState.angHarmonic = Number(angHBtn.dataset.harmonic);
        renderCard(sample);
        return;
      }
      const vtBtn = on(".ov-vt-mode-btn");
      if (vtBtn && !vtBtn.disabled) {
        openState.vtMode = vtBtn.dataset.vtMode;
        renderCard(sample);
        return;
      }
      const rotPlaneBtn = on(".ov-rot-plane-btn");
      if (rotPlaneBtn) {
        openState.rotPlane = rotPlaneBtn.dataset.plane;
        renderCard(sample);
        return;
      }
      if (on(".ov-fig-box")) {
        const figBox = on(".ov-fig-box");
        if (figBox.dataset.empty === "true") return;
        const figCard = on("[data-drill-test]");
        const drillTest = figCard?.dataset.drillTest;
        if (card.dataset.open !== undefined) {
          const info = figData.get(figBox);
          if (info) {
            openFigLightbox(info, card);
            return;
          }
          if (drillTest) recorded.choose(sample.uid, drillTest);
          openState.raw = true;
          card.querySelector(".ov-drawer-raw")?.setAttribute("aria-expanded", "true");
          syncDetailVisibility(card);
          card.querySelector(".raw-plots, .charts-panel")?.scrollIntoView({ block: "nearest" });
        } else {
          toggle(sample, card, drillTest || choice.test);
        }
        return;
      }
      if (on(".ov-picture")) {
        const strip = on(".ov-strip");
        const { plots = [] } = drawn.get(strip) ?? {};
        const at = [...strip.querySelectorAll(".ov-picture")].indexOf(on(".ov-picture"));
        return plots[at] ? recorded.openPictures(plots, at) : undefined;
      }
      if (draw.pointedOut(event, card)) return;
      if (on(".ov-enlarge, .ov-loops .ov-box:not(.ov-none)")) {
        const b = drawn.get(on(".ov-block"))?.block;
        if (b) return void window.SpinLabOverviewLarge.open(sample, b, Number(on(".ov-panel").dataset.harmonic));
      }
      const tempBtn = on("button.ov-card-temp[data-card-temp]");
      if (tempBtn) {
        const nextTemp = Number(tempBtn.dataset.cardTemp);
        if (Number.isFinite(nextTemp) && nextTemp !== cardTemperature(sample)) {
          cardTemp.set(sample.uid, nextTemp);
          delete card.dataset.angle;
          renderCard(sample);
        }
        return;
      }
      if (on(".ov-toggle, .ov-card > header")) toggle(sample, card);
    });

    list.addEventListener("change", (event) => {
      const card = event.target.closest(".ov-card");
      if (!card) return;
      const sample = samples.find(({ uid }) => uid === card.dataset.uid);
      if (!sample) return;
      if (event.target.matches(".ov-angle-block")) { openState.blockKey = event.target.value; renderCard(sample); }
      else if (event.target.matches(".ov-temp-device")) { openState.deviceKey = event.target.value; renderCard(sample); }
      else if (event.target.matches(".ov-mr-channel")) { openState.mrChannel = event.target.value; renderCard(sample); }
      else if (event.target.matches(".ov-infer-local")) { openState.inferPetals = event.target.checked; renderCard(sample); }
    });

    document.addEventListener("click", (event) => {
      if (!event.target.closest(".ov-more-wrap")) closeMenus();
      const filtersWrap = event.target.closest(".ov-filters-wrap");
      const panel = byId("ov-filters-panel");
      if (!filtersWrap && panel && !panel.hidden) {
        panel.hidden = true;
        byId("ov-filters-toggle").setAttribute("aria-expanded", "false");
      }
      const newSampleWrap = event.target.closest(".ov-new-sample-wrap");
      const newSampleMenu = byId("ov-new-sample-menu");
      if (!newSampleWrap && newSampleMenu && !newSampleMenu.hidden) {
        newSampleMenu.hidden = true;
        byId("ov-new-sample-toggle").setAttribute("aria-expanded", "false");
      }
    });

    document.addEventListener("keydown", (event) => {
      if (event.key === "Escape") {
        closeMenus();
        const panel = byId("ov-filters-panel");
        if (panel && !panel.hidden) { panel.hidden = true; byId("ov-filters-toggle").setAttribute("aria-expanded", "false"); }
        const newSampleMenu = byId("ov-new-sample-menu");
        if (newSampleMenu && !newSampleMenu.hidden) { newSampleMenu.hidden = true; byId("ov-new-sample-toggle").setAttribute("aria-expanded", "false"); }
        return;
      }
      if (!openKey) return;
      if (event.target.matches("input, select, textarea")) return;
      if (event.key === "ArrowLeft") { event.preventDefault(); stepOpenSample(-1); }
      else if (event.key === "ArrowRight") { event.preventDefault(); stepOpenSample(1); }
    });

    byId("library-mode-tabs").addEventListener("click", (event) => {
      const btn = event.target.closest("button[data-view]");
      if (btn) showView(btn.dataset.view);
    });
    byId("ov-fig-lightbox")?.addEventListener("click", (event) => {
      if (event.target === event.currentTarget) event.currentTarget.close();
    });
    byId("ov-material").addEventListener("change", (event) => {
      choose({ material: event.target.value });
      renderControls();
      renderClosedCards();
      arrange();
    });
    byId("ov-orientations").addEventListener("click", (event) => {
      const btn = event.target.closest("button[data-orientation]");
      if (!btn) return;
      choose({ orientation: btn.dataset.orientation });
      renderControls();
      renderClosedCards();
      arrange();
    });
    byId("ov-sort").addEventListener("change", (event) => { choose({ sort: event.target.value }); arrange(); });
    byId("ov-filters-toggle").addEventListener("click", () => {
      const panel = byId("ov-filters-panel");
      const next = panel.hidden;
      const newSampleMenu = byId("ov-new-sample-menu");
      if (next && newSampleMenu && !newSampleMenu.hidden) {
        newSampleMenu.hidden = true;
        byId("ov-new-sample-toggle").setAttribute("aria-expanded", "false");
      }
      panel.hidden = !next;
      byId("ov-filters-toggle").setAttribute("aria-expanded", String(next));
    });
    byId("ov-new-sample-toggle").addEventListener("click", () => {
      const menu = byId("ov-new-sample-menu");
      const next = menu.hidden;
      const panel = byId("ov-filters-panel");
      if (next && panel && !panel.hidden) {
        panel.hidden = true;
        byId("ov-filters-toggle").setAttribute("aria-expanded", "false");
      }
      menu.hidden = !next;
      byId("ov-new-sample-toggle").setAttribute("aria-expanded", String(next));
    });
    byId("ov-measured-only").addEventListener("change", (event) => { choose({ measuredOnly: event.target.checked }); renderControls(); renderClosedCards(); arrange(); });
    byId("ov-starred").addEventListener("change", (event) => { choose({ starred: event.target.checked }); renderControls(); renderClosedCards(); arrange(); });
    byId("ov-need-angles").addEventListener("change", (event) => { choose({ needAngles: event.target.checked }); renderControls(); renderClosedCards(); arrange(); });
    byId("ov-show-paused").addEventListener("change", (event) => {
      choose({ showPaused: event.target.checked });
      state.filters.showPaused = event.target.checked;
      renderControls();
      arrange();
    });
    byId("ov-angle-filter").addEventListener("change", (event) => { choose({ minAngles: Number(event.target.value) || 0 }); renderControls(); renderClosedCards(); arrange(); });
    byId("ov-tests").addEventListener("click", (event) => {
      const button = event.target.closest("[data-test]");
      if (!button) return;
      choose({ test: button.dataset.test });
      renderControls();
      renderClosedCards();
      renderSampleList();
    });
    byId("ov-plane-tabs").addEventListener("click", (event) => {
      const button = event.target.closest("button[data-plane]");
      if (!button) return;
      choose({ plane: button.dataset.plane });
      renderControls();
      renderClosedCards();
      arrange();
    });
    byId("ov-seen").addEventListener("click", () => {
      markSeen(samples);
      document.querySelectorAll(".ov-new-dot").forEach((tag) => tag.remove());
    });
  }

  registerFeature({
    attachEvents(base) {
      base();
      state.filters.showPaused = Boolean(choice.showPaused);
      attach();
    },
    renderSampleList(base) {
      document.body.classList.add("lib-cards");
      base();
      syncOpen();
      renderControls();
      arrange();
      showPending();
      showTrashedNotice();
    },
    stepSelectedSample() {},
    reRender(base) {
      base();
      if (state.library !== published) void load();
    },
  });
})();
