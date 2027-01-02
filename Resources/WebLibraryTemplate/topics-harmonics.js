// One immutable update. All measured devices share each panel. Only the ranking uses a reference.
// The signed figure sidecars own the signal selection, analytical results and screening decisions.
(function () {
  "use strict";
  const R = window.Research;
  const { esc } = R;
  const channels = [null, ["1ω X", "mV", 1e3], ["2ω Y", "nV", 1e9], ["3ω X", "μV", 1e6]];
  const palette = ["#2878d0", "#d76623", "#168573", "#9657ca", "#c44c85", "#8c7627", "#4b67bc", "#538235", "#ad5260", "#658798"];
  const label = device => device.replace(/deg$/, "°");
  // Repeated sweeps of a device: the colour itself, then lighter and darker by turns, as SpinLab's own figures draw them.
  const shades = [["#fff", 0], ["#fff", 50], ["#000", 40], ["#fff", 25], ["#000", 20]];
  function shade(color, number) {
    const [toward, percent] = shades[(Math.max(number, 1) - 1) % shades.length];
    return percent ? `color-mix(in srgb, ${toward} ${percent}%, ${color})` : color;
  }
  const number = value => Number(value.toPrecision(4));
  const values = v => Array.isArray(v) && v.length > 1 && v.every(Number.isFinite);
  const key = (sample, t, current, frequency) => JSON.stringify([sample, t, current, frequency]);
  const mean = v => v.reduce((a, b) => a + b, 0) / v.length;
  const degrees = t => Math.round(t * 10) / 10;
  const usable = c => [c.temp, c.current, c.frequency].every(Number.isFinite) && c.current > 0 && c.frequency > 0;
  // Workbench records with each figure which condition of its Sample it shows (`conditions.group`). Figures of one Sample
  // with the same group are one row, whatever other Samples were measured at. Nothing is grouped again here.
  function recorded({ temperatureK: temp, columnTemperatureK: column, currentRmsA: current, frequencyHz: frequency }) {
    return { temp, column, current, frequency };
  }
  // Updates saved before that: the temperature is the one the update's coverage lists the figure under, which is
  // Workbench's own per Sample. Current and frequency are grouped within the Sample; only the column looks at the others.
  function unrecorded(figures, coverage) {
    const placed = new Map((coverage || []).filter(r => Number.isFinite(r.temperatureK)).flatMap(r => (r.figures || []).map(id => [id, r.temperatureK])));
    const known = figures.map(f => ({ f, temp: placed.get(f.id) ?? f.temperatureK, current: f.conditions?.currentRmsA, frequency: f.conditions?.frequencyHz }))
      .filter(usable);
    const columns = nominal(known.map(c => c.temp), () => 0.5);
    return new Map(known.map(c => {
      const own = known.filter(o => o.f.sampleUID === c.f.sampleUID);
      return [c.f, { temp: c.temp, column: columns.get(c.temp), current: nominal(own.map(o => o.current), v => 0.02 * v).get(c.current),
        frequency: nominal(own.map(o => o.frequency), v => 0.02 * v).get(c.frequency) }];
    }));
  }
  function nominal(all, tolerance) {
    const groups = [];
    for (const v of [...new Set(all)].sort((a, b) => a - b)) {
      const last = groups[groups.length - 1];
      if (last && v - last[0] <= tolerance(last[0])) last.push(v);
      else groups.push([v]);
    }
    return new Map(groups.flatMap(g => g.map(v => [v, mean(g)])));
  }
  // The excitation is a mean over sweeps: two digits tell different settings apart, not the noise of one.
  const setting = row => JSON.stringify([row.current, row.frequency].map(v => v.toPrecision(2)));
  const units = (row) => `${number(row.current * 1000)} mA · ${number(row.frequency)} Hz`;
  const byAngle = (a, b) => Number(b === "0deg") - Number(a === "0deg") || parseFloat(a) - parseFloat(b) || a.localeCompare(b);

  // Never give an ordinary X loop an inferred component label or fall back from Y to X.
  async function read(ctx, update, f) {
    if (!/^fig_[\w-]+$/.test(f.id) || f.data !== "figures/" + f.id + ".json") return null;
    const response = await R.getJson(`${ctx.topicId}/updates/${update.id}/${f.data}`, "spinlab.figure-data/");
    const data = response.data, report = data?.harmonicReport;
    // A file that did not arrive says nothing about what was measured: never show it as missing data.
    if (response.status !== "ok") return { unloaded: true, traces: [], pairs: [] };
    if (data.figureID !== f.id || data.kind !== f.kind || data.view !== f.view ||
        report?.schema !== "spinlab.harmonic-report/v1" || report.component !== (f.harmonic === 2 ? "Y" : "X") ||
        !Array.isArray(report.traces) || !Array.isArray(report.pairs)) return null;
    const refs = f.datasets || [];
    if (!report.traces.every(c => c && f.devices.includes(c.device) &&
        refs.some(ref => ref.id === c.datasetID && ref.revision === c.revision) &&
        values(c.fieldT) && values(c.volts) && c.fieldT.length === c.volts.length)) return null;
    // SpinLab's label of a repeat ends with its number.
    const numbers = new Map((data.curves || []).filter(c => c?.role === "sweep").map(c => [c.datasetID, Number(/ #(\d+)$/.exec(c.label)?.[1] || 0)]));
    const traces = report.traces.map(c => ({ ...c, repeat: numbers.get(c.datasetID) || 0 }));
    return { ...report, traces, stale: refs.some(ref => R.datasetMark(ctx.status, ref)) };
  }

  // The limits belong to the report that was checked with them, not to this page.
  function limits(results) {
    const found = new Set(results.map(r => r?.screening).filter(s => Number.isFinite(s?.minimumCorrelation) && Number.isFinite(s?.maximumMismatch))
      .map(s => `r ≥ ${number(s.minimumCorrelation)} and offset-corrected RMS mismatch ≤ ${number(s.maximumMismatch * 100)}% of the mean peak-to-peak span`));
    return found.size ? [...found].join("; ") : "correlation and offset-corrected RMS mismatch; this report does not record the limits it used";
  }

  function build(figures, results, data, alone) {
    const samples = new Map((data.samples || []).map(s => [s.uid, s]));
    const groups = new Map(), allDevices = new Set();
    const older = unrecorded(figures.filter(f => !f.conditions?.group), data.coverage);
    figures.forEach((f, i) => {
      const condition = f.conditions?.group ? recorded(f.conditions.group) : older.get(f);
      if (!samples.has(f.sampleUID) || !condition || !usable(condition)) return;
      const id = key(f.sampleUID, condition.temp, condition.current, condition.frequency);
      const row = groups.get(id) || { sample: f.sampleUID, ...condition, plots: {}, devices: new Set() };
      // Two candidate panels with the same identity are ambiguous. Never choose by arrival order.
      row.plots[f.harmonic] = f.harmonic in row.plots ? { ambiguous: true, traces: [], pairs: [] } : results[i];
      f.devices.forEach(d => { row.devices.add(d); allDevices.add(d); });
      groups.set(id, row);
    });
    const rows = [...groups.values()].sort((a, b) => b.temp - a.temp || a.current - b.current || a.frequency - b.frequency);
    const devices = [...allDevices].sort(byAngle);
    const colors = new Map(devices.map((d, i) => [d, palette[i % palette.length]]));
    // Two temperatures of one Sample never share a cell of the table.
    const cells = new Set();
    for (const row of rows) {
      const cell = column => key(row.sample, column, row.current, row.frequency);
      if (!Number.isFinite(row.column) || cells.has(cell(row.column))) row.column = row.temp;
      cells.add(cell(row.column));
    }
    const temps = [...new Set(rows.map(r => r.column))].sort((a, b) => b - a);
    const names = new Map([...samples].map(([uid, sample]) => [uid, sample.name || sample.batch || uid]));
    // The ranking shows the batch ID alone when that names one Sample; the panels keep the full name.
    const batches = [...samples.values()].map(s => s.batch);
    const short = new Map([...samples].map(([uid, s]) => [uid, s.batch && batches.filter(b => b === s.batch).length === 1 ? s.batch : names.get(uid)]));
    const series = new Map();
    for (const row of rows) {
      const others = [...row.devices].filter(d => d !== "0deg").sort(byAngle);
      for (const device of others) {
        const id = key(row.sample, device, row.current, row.frequency);
        if (!series.has(id)) series.set(id, { ...row, device, readings: new Map() });
        series.get(id).readings.set(row.column, row);
      }
    }
    // A device measured alone has nothing to overlay. Name it, so that it does not look unmeasured.
    const single = new Map();
    for (const f of alone) {
      const id = JSON.stringify([f.sampleUID, f.temperatureK, f.devices[0]]);
      const entry = single.get(id) || { sample: f.sampleUID, temp: f.temperatureK, device: f.devices[0], harmonics: new Set() };
      single.set(id, { ...entry, harmonics: entry.harmonics.add(f.harmonic) });
    }
    return { limits: limits(results), samples, names, short, devices, colors, temps, rows, series: [...series.values()], single: [...single.values()] };
  }

  function result(entry, temp, harmonic) {
    const row = entry.readings.get(temp);
    if (!row) return null;
    if (row.plots[1]?.unloaded || row.plots[harmonic]?.unloaded) return undefined;
    const pair = h => {
      const plot = row.plots[h];
      if (!plot || plot.stale) return null;
      const matches = plot.pairs.filter(p => p?.devices?.[0] === "0deg" && p.devices[1] === entry.device);
      return matches.length === 1 ? matches[0] : null;
    };
    const control = pair(1);
    if (control?.passes === false) return false;
    if (control?.passes !== true) return null;
    // The value itself also needs its own comparison with the 0° device: without one there is no number.
    const p = pair(harmonic);
    if (!p) return null;
    const v = harmonic === 2 ? p.correlation : p.deltaVolts;
    if (!Number.isFinite(v) || (harmonic === 2 && Math.abs(v) > 1)) return null;
    return harmonic === 3 ? v * 1e6 : v;
  }

  function graph(model, row, h, index, big = false) {
    const [title, unit, factor] = channels[h];
    const traces = row.plots[h]?.traces || [];
    const caption = `<figcaption>${title} <small>${unit}</small></figcaption>`;
    if (row.plots[h]?.unloaded) return `<figure>${caption}<p class="hr-empty">Could not load</p></figure>`;
    if (row.plots[h]?.ambiguous) return `<figure>${caption}<p class="hr-empty">Several figures at these conditions, see Standard plots</p></figure>`;
    if (!traces.length) return `<figure>${caption}<p class="hr-empty">Unavailable</p></figure>`;
    let xmax = 0, ymax = 0;
    for (const trace of traces) {
      for (const x of trace.fieldT) xmax = Math.max(xmax, Math.abs(x));
      for (const y of trace.volts) ymax = Math.max(ymax, Math.abs(y));
    }
    if (!xmax) return `<figure>${caption}<p class="hr-empty">No field range</p></figure>`;
    const lines = traces.map(c => {
      const points = c.fieldT.map((x, i) => `${(196 + 140 * x / xmax).toFixed(2)},${(92 - 74 * c.volts[i] / (ymax || 1)).toFixed(2)}`).join(" ");
      return `<polyline data-device="${esc(c.device)}" data-repeat="${c.repeat}" stroke="${shade(model.colors.get(c.device), c.repeat)}" points="${points}"/>`;
    }).join("");
    const missing = [...row.devices].filter(d => !traces.some(c => c.device === d));
    const ticks = [-1, 0, 1].map(i => `<text x="${196 + i * 140}" y="193">${number(i * xmax)}</text>
      ${i && !ymax ? "" : `<text x="49" y="${97 - 74 * i}" text-anchor="end">${number(i * ymax * factor)}</text>`}`).join("");
    const svg = `<svg role="img" aria-label="${title} at ${degrees(row.temp)} K" viewBox="-14 0 370 200">
      <path d="M56 18H336V166H56Z M196 18V166 M56 92H336" stroke="var(--line-strong)" fill="none"/>
      <g fill="currentColor" text-anchor="middle" font-size="14">${ticks}</g>
      <g stroke-width="2.4" stroke-linejoin="round" fill="none">${lines}</g></svg>`;
    return `<figure>${caption}${big ? svg : `<button type="button" data-zoom="${index}" data-channel="${h}" aria-label="Enlarge ${title} at ${degrees(row.temp)} K">${svg}</button>`}
      ${missing.length ? `<small>No usable ${title} signal for ${esc(missing.map(label).join(", "))}</small>` : ""}</figure>`;
  }

  function legend(model, rows) {
    const traces = rows.flatMap(r => Object.values(r.plots)).flatMap(p => p?.traces || []);
    const entries = model.devices.filter(d => rows.some(r => r.devices.has(d))).flatMap(d => {
      const numbers = [...new Set(traces.filter(c => c.device === d).map(c => c.repeat))].sort((a, b) => a - b);
      return (numbers.length ? numbers : [0]).map(n => [n ? `${label(d)} #${n}` : label(d), shade(model.colors.get(d), n)]);
    });
    return `<div class="hr-legend">Device angle ${entries.map(([name, color]) =>
      `<span style="--trace:${color}">${esc(name)}</span>`).join("")}</div>`;
  }

  // Why a row is not ranked, or not fully: said next to its curves, which are always shown.
  function rankingNotes(row) {
    const sweeps = d => Math.max(0, ...Object.values(row.plots).map(p => p?.traces.filter(c => c.device === d).length || 0));
    const list = d => d.map(label).join(", ");
    const devices = [...row.devices].sort(byAngle), others = devices.filter(d => d !== "0deg");
    const repeated = devices.filter(d => sweeps(d) > 1);
    const notes = repeated.map(d => `${label(d)} has ${sweeps(d)} sweeps, all shown, not ranked`);
    if (Object.values(row.plots).some(p => p?.unloaded)) notes.push("Some curves could not be loaded; reload the page");
    if (row.plots[1]?.unloaded) return notes;
    if (!row.devices.has("0deg")) return [...notes, "No 0° reference, not ranked"];
    if (!row.plots[1] || row.plots[1].ambiguous) return [...notes, "No 1ω check, not ranked"];
    const checks = new Map(row.plots[1].pairs.filter(p => p?.devices?.[0] === "0deg").map(p => [p.devices[1], p]));
    for (const d of others) {
      const p = checks.get(d);
      if (p?.passes === false) notes.push(`1ω mismatch vs 0° at ${label(d)}` + (Number.isFinite(p.correlation) && Number.isFinite(p.mismatch)
        ? ` (r = ${p.correlation.toFixed(3)}, difference ${(p.mismatch * 100).toFixed(1)}%)` : "") + ", not ranked");
    }
    const unchecked = others.filter(d => !checks.has(d) && !repeated.includes(d) && !repeated.includes("0deg"));
    if (unchecked.length) notes.push(`1ω of ${list(unchecked)} cannot be compared with 0° over the same field sweep, not ranked`);
    return notes;
  }

  function samplePanel(model, update, uid, full) {
    const rows = model.rows.filter(r => r.sample === uid);
    const sample = model.samples.get(uid);
    const box = `<div class="hr-head"><h3>${esc(model.names.get(uid))}</h3>${legend(model, rows)}</div>`;
    const plots = rows.map(row => {
      const omitted = [...new Set(rows.flatMap(r => [...r.devices]))].filter(d => !row.devices.has(d));
      const marks = (Object.values(row.plots).some(p => p?.stale) ? " · Dataset changed" : "") +
        (omitted.length ? ` · No loop of ${esc(omitted.map(label).join(", "))} at these conditions` : "");
      const warning = rankingNotes(row).map(n => ` · ${esc(n)}`).join("");
      return `<div class="hr-temp"><strong>${degrees(row.temp)} K</strong> <span>${units(row)}</span><small>${marks}${warning}</small></div>
        <div class="hr-plots">${[1, 2, 3].map(h => graph(model, row, h, model.rows.indexOf(row))).join("")}</div>`;
    }).join("");
    const alone = model.single.filter(s => s.sample === uid).map(s =>
      `<p class="rs-muted">${esc(s.temp ?? "?")} K · ${esc([...s.harmonics].sort().map(h => h + "ω").join(", "))}: only ${esc(label(s.device))} measured, see Standard plots</p>`).join("");
    const empty = (update.data.coverage || []).filter(r => r.sampleUID === uid && r.state !== "drawn");
    const notes = empty.map(r => `<li>${esc(r.temperatureK ?? "?")} K · ${esc(r.harmonic ?? "?")}ω · ${esc(r.reason || r.state)}</li>`).join("");
    const analysis = (update.data.claims || []).filter(c => (update.data.evidence || []).some(e =>
      e.sampleUID === uid && (c.evidence || []).includes(e.id))).map(c => `<p>${esc(c.text)} <a href="#claim-${esc(c.id)}">Evidence</a></p>`).join("");
    return `${box}${full ? analysis || '<p class="rs-muted">No finding recorded for this sample.</p>' : ""}
      ${plots || '<p>No comparable loops.</p>'}${alone}
      ${plots ? '<p class="hr-axis">μ₀H (T) · Constant offset only · Independent panel scales</p>' : ""}
      ${full ? `${notes ? `<ul>${notes}</ul>` : ""}${R.sampleChip(sample)}` : ""}`;
  }

  function mount(root, model, update) {
    const host = document.createElement("div");
    host.className = "hr-report";
    const ids = [...model.samples.keys()];
    const first = R.leadFigure(update.data)?.sampleUID;
    let uid = model.rows.some(r => r.sample === first) ? first : model.rows[0].sample;
    let harmonic = 3, sort = model.temps[0];
    const multi = new Set(model.rows.map(setting)).size > 1 ||
      new Set(model.rows.map(r => key(r.sample, 0, r.current, r.frequency))).size > new Set(model.rows.map(r => r.sample)).size;
    const si = document.createElement("details");
    si.className = "hr-report hr-si";
    si.innerHTML = `<summary>Details · All ${ids.length} samples</summary><div></div>`;
    const fill = () => {
      if (!si.lastElementChild.children.length) si.lastElementChild.innerHTML = ids.map((id, i) =>
        `<article class="hr-card" id="hr-s${i}">${samplePanel(model, update, id, true)}</article>`).join("");
    };
    si.addEventListener("toggle", () => { if (si.open) fill(); });
    const render = () => {
      const second = harmonic === 2, metric = e => result(e, sort, harmonic);
      const entries = [...model.series].sort((a, b) => (Number.isFinite(metric(a)) ? metric(a) : Infinity) -
        (Number.isFinite(metric(b)) ? metric(b) : Infinity) || model.names.get(a.sample).localeCompare(model.names.get(b.sample)));
      const max = second ? 1 : entries.reduce((m, e) => model.temps.reduce((n, t) => Math.max(n, Math.abs(result(e, t, harmonic) || 0)), m), 0);
      const cell = v => {
        if (!Number.isFinite(v)) return `<span>${v === false ? "—" : v === undefined ? "Not loaded" : "N/A"}</span>`;
        const width = Math.abs(v) / (max || 1) * 50;
        return `<span class="hr-value"><i><b style="width:${width}%;left:${v < 0 ? 50 - width : 50}%;background:var(--hr-${v < 0 ? "neg" : "pos"})"></b></i>${v > 0 ? "+" : ""}${v.toFixed(3)}</span>`;
      };
      const scroll = host.querySelector(".hr-scroll")?.scrollLeft || 0;
      host.innerHTML = `<div class="hr-card">
        <div class="hr-head"><h3>${second ? "2ω Y correlation" : "Δ3ω X"}</h3><div>${[3, 2].map(h =>
          `<button data-metric="${h}" aria-pressed="${h === harmonic}">${channels[h][0]}</button>`).join("")}</div></div>
        <p>${second ? "Loop correlation (r) vs 0°" : "Device − 0° · Zero-field window (μV)"}</p>
        <div class="hr-legend"><span style="--trace:var(--hr-neg)">${second ? "Opposite" : "Lower"}</span>
          <span style="--trace:var(--hr-pos)">${second ? "Aligned" : "Higher"}</span></div>
        <div class="hr-scroll"><div class="hr-table" style="--count:${model.temps.length}">
          <div class="hr-rank"><strong>Device</strong>${model.temps.map(t =>
            `<button data-sort="${t}" aria-pressed="${t === sort}">${degrees(t)} K${t === sort ? " ↑" : ""}</button>`).join("")}</div>
          ${entries.map(e => `<button class="hr-rank" data-sample="${ids.indexOf(e.sample)}" aria-pressed="${uid === e.sample}">
            <strong>${esc(model.short.get(e.sample))} · ${esc(label(e.device))}${multi ? `<small>${units(e)}</small>` : ""}</strong>
            ${model.temps.map(temp => cell(result(e, temp, harmonic))).join("")}</button>`).join("")}
        </div></div><p>— Failed 1ω check · N/A No reliable comparison</p>
        <details><summary>Screening method</summary><p>One sweep per device, compared within each field direction. The 1ω check is an exploratory screen: ${model.limits}. No ranking without 0°. Check phase and wiring before interpreting 2ω Y.</p></details></div>
        <div class="hr-card hr-selected">${samplePanel(model, update, uid, false)}<button data-si>View sample analysis ↓</button></div>`;
      host.querySelector(".hr-scroll").scrollLeft = scroll;
      if (model.temps.length > 2) host.querySelector(".hr-scroll").setAttribute("aria-label", "Scroll for more temperatures");
    };
    const zoom = (row, h) => {
      const dialog = document.createElement("dialog");
      dialog.className = "hr-report hr-dialog";
      dialog.innerHTML = `<form method="dialog"><button>Close ×</button></form><h3>${esc(model.names.get(row.sample))} · ${degrees(row.temp)} K</h3>
        ${legend(model, [row])}${graph(model, row, h, 0, true)}<p>Magnetic field μ₀H (T)</p>`;
      root.append(dialog);
      dialog.onclose = () => dialog.remove();
      dialog.showModal();
    };
    const click = event => {
      const b = event.target.closest("button");
      if (!b) return;
      if (b.hasAttribute("data-zoom")) return zoom(model.rows[+b.dataset.zoom], +b.dataset.channel);
      if (b.hasAttribute("data-si")) {
        si.open = true;
        fill();
        si.querySelector("#hr-s" + ids.indexOf(uid)).scrollIntoView();
        return;
      }
      if (b.dataset.metric) harmonic = +b.dataset.metric;
      else if (b.dataset.sort) sort = +b.dataset.sort;
      else if (b.dataset.sample) uid = ids[+b.dataset.sample];
      else return;
      render();
      if (b.dataset.sample && matchMedia("(max-width:899px)").matches) host.querySelector(".hr-selected").scrollIntoView();
    };
    host.addEventListener("click", click);
    si.addEventListener("click", click);
    render();
    const section = root.querySelector(".rs-plot");
    const standard = document.createElement("details");
    standard.className = "rs-details";
    standard.innerHTML = "<summary>Standard plots and coverage</summary>";
    standard.open = Boolean(R.params().get("k") || location.hash === "#figures");
    section.replaceWith(host, standard);
    standard.append(section);
    root.append(si);
    root.classList.add("hr-page");
  }

  R.mountHarmonics = async (root, ctx, update) => {
    const figures = (update.data.figures || []).filter(f => f.kind === "loopOverlay" && f.view === "processed" &&
      [1, 2, 3].includes(f.harmonic) && f.origin?.source === "spinlab" && f.origin?.parameters?.harmonicReport === "v1" &&
      Array.isArray(f.devices) && f.devices.length >= 2 && f.devices.every(d => typeof d === "string" && /^-?\d+(?:\.\d+)?deg$/.test(d)));
    if (!figures.length) return;
    const results = [];
    // Keep outstanding sidecar requests bounded on large batches.
    for (let i = 0; i < figures.length; i += 8) {
      results.push(...await Promise.all(figures.slice(i, i + 8).map(f => read(ctx, update, f).catch(() => null))));
    }
    if (!results.some(r => r?.traces.length)) throw new Error("Missing harmonic data");
    const alone = (update.data.figures || []).filter(f => f.kind === "loopOverlay" && f.view === "processed" &&
      [1, 2, 3].includes(f.harmonic) && Array.isArray(f.devices) && f.devices.length === 1 && typeof f.devices[0] === "string");
    const model = build(figures, results, update.data, alone);
    if (model.rows.length) mount(root, model, update);
  };
})();
