// One drawing module for the web Library's combined figures (specs/05_PLOT_RULES.md#combined-figures).
// Turns recorded curve arrays into standalone SVG strings in two sizes ("full" and "small") with identical
// colours, order and stack offsets. Pure computation and SVG rendering — no DOM or network calls.
(function () {
  const FONT = "Arial, Liberation Sans, sans-serif";
  const STACK_GAP = 0.3;
  const ZERO_COLOR = "#9CA3AF";
  const TEMP_STOPS = ["#1E3A8A", "#2563EB", "#0891B2", "#059669", "#EA580C", "#B91C1C"];
  const SERIES = ["#1F77B4", "#FF7F0E", "#2CA02C", "#D62728", "#9467BD", "#8C564B", "#E377C2", "#7F7F7F", "#BCBD22", "#17BECF"];
  const PLUS = "#DC2626";
  const MINUS = "#2563EB";
  const SIGNAL = { 1: "x", 2: "y", 3: "x" };
  // Exact matching only in JS; Swift (RawPlotConditionGrouping) owns tolerance-based T/I/f grouping.

  const esc = (s) =>
    String(s ?? "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");

  const num = (v, d = 2) => (Number.isFinite(v) ? v.toFixed(d) : "0");

  function hexToRgb(hex) {
    const clean = hex.replace("#", "");
    return [
      parseInt(clean.slice(0, 2), 16),
      parseInt(clean.slice(2, 4), 16),
      parseInt(clean.slice(4, 6), 16),
    ];
  }

  function rgbToHex(r, g, b) {
    const to = (c) => Math.max(0, Math.min(255, Math.round(c))).toString(16).padStart(2, "0");
    return `#${to(r)}${to(g)}${to(b)}`.toUpperCase();
  }

  function gradientColor(t) {
    const clamped = Math.max(0, Math.min(1, t));
    const scaled = clamped * (TEMP_STOPS.length - 1);
    const lo = Math.floor(scaled);
    const hi = Math.min(TEMP_STOPS.length - 1, lo + 1);
    const frac = scaled - lo;
    const [r0, g0, b0] = hexToRgb(TEMP_STOPS[lo]);
    const [r1, g1, b1] = hexToRgb(TEMP_STOPS[hi]);
    return rgbToHex(r0 + (r1 - r0) * frac, g0 + (g1 - g0) * frac, b0 + (b1 - b0) * frac);
  }

  /** One colour per sorted value (temperature or field), evenly spaced cold-to-warm by rank. */
  function temperatureColors(values) {
    const ordered = [...new Set(values.filter((v) => Number.isFinite(v)))].sort((a, b) => a - b);
    const map = new Map();
    const denom = Math.max(ordered.length - 1, 1);
    ordered.forEach((v, i) => map.set(v, gradientColor(i / denom)));
    return map;
  }

  /** SpinLab's uniformGapVertical stack rule (gap = 0.3 of the largest peak-to-peak). */
  function stackOffsets(curves, gap = STACK_GAP) {
    if (!curves.length) return [];
    const bounds = curves.map((c) => {
      let lo = Infinity;
      let hi = -Infinity;
      for (const y of c.y) {
        if (!Number.isFinite(y)) continue;
        if (y < lo) lo = y;
        if (y > hi) hi = y;
      }
      return { lo: lo === Infinity ? 0 : lo, hi: hi === -Infinity ? 0 : hi };
    });
    const maxPP = Math.max(0, ...bounds.map((b) => b.hi - b.lo));
    const clear = gap * maxPP;
    const offsets = [0];
    for (let i = 1; i < curves.length; i += 1) {
      offsets.push(offsets[i - 1] + bounds[i - 1].hi - bounds[i].lo + clear);
    }
    return offsets;
  }

  function isSignalComponent(entry) {
    if (entry.component == null) return true;
    if (entry.harmonic == null) return true;
    return SIGNAL[entry.harmonic] === entry.component;
  }

  function sameCurrent(a, b) {
    if (!Number.isFinite(a) || !Number.isFinite(b)) return false;
    return Math.abs(a) === Math.abs(b);
  }

  function sameFrequency(a, b) {
    const fa = Number.isFinite(a) ? a : null;
    const fb = Number.isFinite(b) ? b : null;
    return fa === fb;
  }

  function angleOf(device) {
    const m = /^(-?\d+(?:\.\d+)?)deg$/.exec(device ?? "");
    return m ? Number(m[1]) : null;
  }

  function sortDevices(entries) {
    return [...entries].sort((a, b) => {
      const aa = angleOf(a.device);
      const bb = angleOf(b.device);
      if (aa !== null && bb !== null) return aa - bb;
      if (aa !== null) return -1;
      if (bb !== null) return 1;
      return String(a.device ?? "").localeCompare(String(b.device ?? ""), "en", { numeric: true });
    });
  }

  function formatTemp(t) {
    if (!Number.isFinite(t)) return "? K";
    return Number.isInteger(t) ? `${t} K` : `${Number(t.toFixed(1))} K`;
  }

  function formatField(fieldT) {
    if (!Number.isFinite(fieldT)) return "? T";
    const abs = Math.abs(fieldT);
    const useMt = abs > 0 && abs < 1;
    const val = useMt ? fieldT * 1000 : fieldT;
    const unit = useMt ? "mT" : "T";
    const nearest = Math.round(val);
    if (nearest !== 0 && Math.abs(val - nearest) <= 0.005 * Math.abs(nearest)) {
      return `${nearest} ${unit}`;
    }
    if (Math.abs(val) < 1e-6) return `0 ${unit}`;
    return `${Number(val.toPrecision(3))} ${unit}`;
  }

  const ROT_PLANES = ["XY", "YZ", "XZ"];
  const ROT_PLANE_RE = /(?<![a-z0-9])(xy|yz|xz)(?![a-z0-9])/i;

  function rotationPlane(entry) {
    const raw = typeof entry?.plane === "string" ? entry.plane.trim().toUpperCase() : "";
    if (ROT_PLANES.includes(raw)) {
      return { plane: raw, defaulted: Boolean(entry.planeDefaulted) };
    }
    const text = String(entry?.file ?? "").replace(/_/g, " ");
    const match = ROT_PLANE_RE.exec(text);
    if (match) return { plane: match[1].toUpperCase(), defaulted: false };
    return { plane: "XY", defaulted: true };
  }

  function rotationPlanes(entries) {
    const present = new Set((entries ?? []).map((e) => rotationPlane(e).plane));
    return ROT_PLANES.filter((p) => present.has(p));
  }

  function formatDevice(device) {
    const a = angleOf(device);
    if (a !== null) return `${a}°`;
    return String(device ?? "").trim();
  }

  function fieldKey(fieldT) {
    return Number.isFinite(fieldT) ? formatField(fieldT) : null;
  }

  function formatFieldUnit(maxAbsT) {
    if (Number.isFinite(maxAbsT) && maxAbsT > 0 && maxAbsT < 1) return { factor: 1000, unit: "mT" };
    return { factor: 1, unit: "T" };
  }

  function formatSignalUnit(maxAbs, baseUnit = "Ω") {
    if (baseUnit !== "Ω" && baseUnit !== "V") return { factor: 1, unit: baseUnit };
    if (maxAbs > 0 && maxAbs < 1e-3) return { factor: 1e6, unit: `μ${baseUnit}` };
    if (maxAbs > 0 && maxAbs < 1) return { factor: 1e3, unit: `m${baseUnit}` };
    return { factor: 1, unit: baseUnit };
  }

  function niceTicks(lo, hi, target = 5) {
    if (!Number.isFinite(lo) || !Number.isFinite(hi) || hi <= lo) return [lo];
    const span = hi - lo;
    const raw = span / Math.max(1, target - 1);
    const mag = 10 ** Math.floor(Math.log10(raw));
    const norm = raw / mag;
    const step = (norm <= 1 ? 1 : norm <= 2 ? 2 : norm <= 2.5 ? 2.5 : norm <= 5 ? 5 : 10) * mag;
    const start = Math.ceil(lo / step - 1e-9) * step;
    const out = [];
    for (let v = start; v <= hi + step * 1e-9; v += step) {
      out.push(Math.abs(v) < step * 1e-9 ? 0 : Number(v.toPrecision(6)));
    }
    return out;
  }

  function extent(lists) {
    let lo = Infinity;
    let hi = -Infinity;
    for (const arr of lists) {
      for (const v of arr) {
        if (!Number.isFinite(v)) continue;
        if (v < lo) lo = v;
        if (v > hi) hi = v;
      }
    }
    if (lo === Infinity) return [0, 1];
    if (lo === hi) return [lo - 1, hi + 1];
    return [lo, hi];
  }

  function polylinePath(x, y, toX, toY) {
    const parts = [];
    for (let i = 0; i < x.length; i += 1) {
      if (!Number.isFinite(x[i]) || !Number.isFinite(y[i])) continue;
      parts.push(`${parts.length ? "L" : "M"}${num(toX(x[i]), 1)} ${num(toY(y[i]), 1)}`);
    }
    return parts.join("");
  }

  function panelDims(size, opts = {}) {
    const small = size === "small";
    return {
      small,
      w: opts.width ?? (small ? 180 : 420),
      h: opts.height ?? (small ? 120 : 300),
      left: small ? 6 : 60,
      right: small ? 6 : 16,
      top: small ? 6 : 16,
      bottom: small ? 6 : 42,
    };
  }

  function frameAndTicks(d, x0, x1, y0, y1, opts = {}) {
    const pw = d.w - d.left - d.right;
    const ph = d.h - d.top - d.bottom;
    const toX = (v) => d.left + ((v - x0) / (x1 - x0)) * pw;
    const toY = (v) => d.h - d.bottom - ((v - y0) / (y1 - y0)) * ph;
    const parts = [];
    // Zero dashed lines
    if (opts.xZero && x0 < 0 && x1 > 0) {
      parts.push(`<line x1="${num(toX(0), 1)}" y1="${d.top}" x2="${num(toX(0), 1)}" y2="${d.h - d.bottom}" stroke="${ZERO_COLOR}" stroke-width="0.9" stroke-dasharray="3,3"/>`);
    }
    if (opts.yZero && y0 < 0 && y1 > 0) {
      parts.push(`<line x1="${d.left}" y1="${num(toY(0), 1)}" x2="${d.w - d.right}" y2="${num(toY(0), 1)}" stroke="${ZERO_COLOR}" stroke-width="0.9" stroke-dasharray="3,3"/>`);
    }
    if (!d.small) {
      const tickSize = opts.tickFontSize ?? 9.5;
      const labelSize = opts.labelFontSize ?? 11;
      const xTickY = d.h - d.bottom + Math.round(tickSize * 1.35);
      const yTickShift = tickSize * 0.35;
      const yLabelX = Math.max(14, Math.round(labelSize * 1.05));
      const xt = opts.xTicks ?? niceTicks(x0, x1, 5);
      const yt = opts.yTicks ?? niceTicks(y0, y1, 5);
      for (const tx of xt) {
        if (tx < x0 - 1e-9 || tx > x1 + 1e-9) continue;
        const px = toX(tx);
        parts.push(`<line x1="${num(px, 1)}" y1="${d.h - d.bottom}" x2="${num(px, 1)}" y2="${d.h - d.bottom - 4.5}" stroke="#000000" stroke-width="1"/>`);
        parts.push(`<line x1="${num(px, 1)}" y1="${d.top}" x2="${num(px, 1)}" y2="${d.top + 4.5}" stroke="#000000" stroke-width="1"/>`);
        parts.push(`<text x="${num(px, 1)}" y="${xTickY}" text-anchor="middle" font-family="${FONT}" font-size="${tickSize}" fill="#000000">${esc(tx)}</text>`);
      }
      for (const ty of yt) {
        if (ty < y0 - 1e-9 || ty > y1 + 1e-9) continue;
        const py = toY(ty);
        parts.push(`<line x1="${d.left}" y1="${num(py, 1)}" x2="${d.left + 4.5}" y2="${num(py, 1)}" stroke="#000000" stroke-width="1"/>`);
        parts.push(`<line x1="${d.w - d.right}" y1="${num(py, 1)}" x2="${d.w - d.right - 4.5}" y2="${num(py, 1)}" stroke="#000000" stroke-width="1"/>`);
        parts.push(`<text x="${d.left - 6}" y="${num(py + yTickShift, 1)}" text-anchor="end" font-family="${FONT}" font-size="${tickSize}" fill="#000000">${esc(ty)}</text>`);
      }
      if (opts.xLabel) {
        parts.push(`<text x="${num(d.left + pw / 2, 1)}" y="${d.h - 6}" text-anchor="middle" font-family="${FONT}" font-size="${labelSize}" fill="#000000">${esc(opts.xLabel)}</text>`);
      }
      if (opts.yLabel) {
        parts.push(`<text transform="translate(${yLabelX} ${num(d.top + ph / 2, 1)}) rotate(-90)" text-anchor="middle" font-family="${FONT}" font-size="${labelSize}" fill="#000000">${esc(opts.yLabel)}</text>`);
      }
    }
    // Closed frame
    parts.push(`<rect x="${d.left}" y="${d.top}" width="${pw}" height="${ph}" fill="none" stroke="#000000" stroke-width="${d.small ? 0.9 : 1.1}"/>`);
    return { svg: parts.join(""), toX, toY };
  }

  function wrapSvg(w, h, body, ariaLabel, defs = "") {
    return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${w} ${h}" width="${w}" height="${h}" role="img" aria-label="${esc(ariaLabel)}">${defs}${body}</svg>`;
  }

  function arrowDef(id = "slcf-arrow") {
    return `<defs><marker id="${id}" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="6" markerHeight="6" orient="auto"><path d="M0 1L7 4L0 7Z" fill="#000000"/></marker></defs>`;
  }

  function coldestArrows(curve, offset, toX, toY, markerId = "slcf-arrow") {
    if (!curve || curve.x.length < 6) return "";
    // Find one rising and one falling segment near mid-field.
    let rise = null;
    let fall = null;
    let minY = Infinity;
    let maxY = -Infinity;
    for (const v of curve.y) {
      if (v < minY) minY = v;
      if (v > maxY) maxY = v;
    }
    const midX = 0.5 * (Math.min(...curve.x) + Math.max(...curve.x));
    let bestR = Infinity;
    let bestF = Infinity;
    for (let i = 1; i < curve.x.length - 1; i += 1) {
      const dx = curve.x[i + 1] - curve.x[i - 1];
      const dist = Math.abs(curve.x[i] - midX);
      if (dx > 0 && dist < bestR) {
        bestR = dist;
        rise = i;
      } else if (dx < 0 && dist < bestF) {
        bestF = dist;
        fall = i;
      }
    }
    const parts = [];
    const spanPx = 26;
    const nudge = 8;
    const addArrow = (idx, dir) => {
      if (idx === null) return;
      const cx = toX(curve.x[idx]);
      const cy = toY(curve.y[idx] + offset) + (dir > 0 ? -nudge : nudge);
      const x1 = cx - (dir * spanPx) / 2;
      const x2 = cx + (dir * spanPx) / 2;
      parts.push(`<line x1="${num(x1, 1)}" y1="${num(cy, 1)}" x2="${num(x2, 1)}" y2="${num(cy, 1)}" stroke="#000000" stroke-width="1.1" marker-end="url(#${markerId})"/>`);
    };
    addArrow(rise, 1);
    addArrow(fall, -1);
    return parts.join("");
  }

  function endLabel(xPx, yPx, text) {
    return `<text x="${num(xPx, 1)}" y="${num(yPx - 3, 1)}" text-anchor="end" font-family="${FONT}" font-size="9" fill="#000000">${esc(text)}</text>`;
  }

  function scaleCurveY(curve, factor) {
    return { x: curve.x, y: curve.y.map((v) => v * factor) };
  }

  function renderStackPanel(items, opts = {}) {
    // items: [{ id, label, curve, color }] sorted bottom->top
    if (!items.length) return { svg: "", offsets: [], colors: [], missing: opts.missing ?? [] };
    const isSmall = (opts.size ?? "full") === "small";
    const resolvedOpts = !isSmall && opts.height == null
      ? { ...opts, height: Math.max(260, 80 + items.length * 42) }
      : opts;
    const d = panelDims(opts.size ?? "full", resolvedOpts);
    const [rawX0, rawX1] = extent(items.map((it) => it.curve.x));
    const maxAbsH = Math.max(Math.abs(rawX0), Math.abs(rawX1));
    const xUnitInfo = opts.xUnit ? { factor: opts.xFactor ?? 1, unit: opts.xUnit } : formatFieldUnit(maxAbsH);
    const scaledItems = items.map((it) => ({
      ...it,
      x: it.curve.x.map((v) => v * xUnitInfo.factor),
      y: it.curve.y.slice(),
    }));
    const rawOffsets = stackOffsets(scaledItems.map((it) => ({ x: it.x, y: it.y })), STACK_GAP);
    const yAll = scaledItems.flatMap((it, i) => it.y.map((v) => v + rawOffsets[i]));
    const maxAbsY = Math.max(Math.abs(Math.min(...yAll)), Math.abs(Math.max(...yAll)));
    const yUnitInfo = opts.yUnit ? { factor: opts.yFactor ?? 1, unit: opts.yUnit } : formatSignalUnit(maxAbsY, opts.baseUnit ?? "Ω");
    const yCurves = scaledItems.map((it) => ({ x: it.x, y: it.y.map((v) => v * yUnitInfo.factor) }));
    const offsets = stackOffsets(yCurves, STACK_GAP);
    const [x0, x1] = extent(yCurves.map((c) => c.x));
    let [y0, y1] = extent(yCurves.map((c, i) => c.y.map((v) => v + offsets[i])));
    const yPad = (y1 - y0 || 1) * (d.small ? 0.06 : 0.1);
    y0 -= yPad * 0.4;
    y1 += yPad * (items.length > 1 ? 1.25 : 0.6);

    const frame = frameAndTicks(d, x0, x1, y0, y1, {
      xZero: opts.xZero !== false,
      yZero: opts.yZero && items.length === 1,
      xLabel: opts.xLabel ?? `μ₀H (${xUnitInfo.unit})`,
      yLabel: opts.yLabel ?? `${opts.yName ?? "R_xy"} (${yUnitInfo.unit})`,
    });
    const body = [frame.svg];
    // Prevent adjacent right-end labels from colliding vertically.
    const pendingLabels = [];
    yCurves.forEach((c, i) => {
      const it = scaledItems[i];
      const shiftedY = c.y.map((v) => v + offsets[i]);
      body.push(`<path data-id="${esc(it.id)}" d="${polylinePath(c.x, shiftedY, frame.toX, frame.toY)}" fill="none" stroke="${it.color}" stroke-width="${d.small ? 1.1 : 1.4}"/>`);
      if (!d.small && it.label) {
        const rightCut = x0 + 0.72 * (x1 - x0);
        let topRight = -Infinity;
        for (let k = 0; k < c.x.length; k += 1) {
          if (c.x[k] >= rightCut && shiftedY[k] > topRight) topRight = shiftedY[k];
        }
        if (topRight === -Infinity) topRight = Math.max(...shiftedY);
        pendingLabels.push({ x: frame.toX(x1) - 4, y: frame.toY(topRight), text: it.label });
      }
    });
    if (pendingLabels.length) {
      // Anchor each label faithfully to its curve's right-end y; only nudge slightly if two adjacent labels collide.
      pendingLabels.sort((a, b) => b.y - a.y); // bottom-most (largest SVG y) first
      const minY = d.top + 10;
      const maxY = d.h - d.bottom - 4;
      let lastY = Infinity;
      for (const lbl of pendingLabels) {
        const clamped = Math.max(minY, Math.min(maxY, lbl.y));
        const placedY = Math.max(minY, Math.min(clamped, lastY - 10));
        body.push(endLabel(lbl.x, placedY, lbl.text));
        lastY = placedY;
      }
    }
    let defs = "";
    if (opts.coldArrows && !d.small && yCurves.length) {
      defs = arrowDef(opts.markerId ?? "slcf-arrow");
      body.push(coldestArrows(yCurves[0], offsets[0], frame.toX, frame.toY, opts.markerId ?? "slcf-arrow"));
    }
    const colors = items.map((it) => it.color);
    return {
      svg: wrapSvg(d.w, d.h, body.join(""), opts.ariaLabel ?? "Stacked figure", defs),
      offsets: rawOffsets,
      colors,
      width: d.w,
      height: d.h,
      xUnit: xUnitInfo.unit,
      yUnit: yUnitInfo.unit,
    };
  }

  /** Converts a lock-in curve (V) to centred Ω when currentMA is known, else centred V; bridge curves stay as recorded Ω. */
  function toDisplayCurve(entry, curve) {
    if (!curve) return null;
    if (entry.component == null) {
      return { x: curve.x.slice(), y: curve.y.slice(), baseUnit: "Ω" };
    }
    const offset = Number.isFinite(entry.centre) ? entry.centre : 0;
    const centred = curve.y.map((v) => v - offset);
    if (Number.isFinite(entry.currentMA) && entry.currentMA !== 0) {
      const currentA = Math.abs(entry.currentMA) * 1e-3;
      return { x: curve.x.slice(), y: centred.map((v) => v / currentA), baseUnit: "Ω" };
    }
    return { x: curve.x.slice(), y: centred, baseUnit: "V" };
  }

  // 1. AHE of one device, temperatures stacked
  function aheStack(entries, curves, opts = {}) {
    const missing = [];
    const usable = entries
      .filter((e) => {
        if (!curves[e.id]) {
          missing.push(`${e.id}: missing curve`);
          return false;
        }
        return true;
      })
      .sort((a, b) => (a.temperatureK ?? Infinity) - (b.temperatureK ?? Infinity));
    if (!usable.length) return { svg: "", offsets: [], colors: [], missing, caption: "No AHE curves available." };
    const tColors = temperatureColors(usable.map((e) => e.temperatureK));
    const displayCurves = usable.map((e) => toDisplayCurve(e, curves[e.id]));
    const hasOhm = displayCurves.some((c) => c.baseUnit === "Ω");
    const hasVolt = displayCurves.some((c) => c.baseUnit === "V");
    const baseUnit = hasOhm ? "Ω" : "V";
    const items = [];
    usable.forEach((e, i) => {
      if (hasOhm && hasVolt && displayCurves[i].baseUnit !== baseUnit) {
        missing.push(`${e.id}: omitted (unit ${displayCurves[i].baseUnit} differs from ${baseUnit})`);
        return;
      }
      items.push({
        id: e.id,
        label: formatTemp(e.temperatureK),
        curve: { x: displayCurves[i].x, y: displayCurves[i].y },
        color: tColors.get(e.temperatureK) ?? SERIES[0],
      });
    });
    const panel = renderStackPanel(items, {
      ...opts,
      baseUnit,
      yName: opts.yName ?? "R_xy",
      coldArrows: true,
      markerId: `slcf-ahe-${Math.abs(usable.length)}`,
      ariaLabel: "AHE temperatures stacked",
    });
    const shiftNote = usable.length > 1 ? "Curves are shifted vertically for clarity (Gap 0.3)." : "Single curve, unshifted.";
    const missNote = missing.length ? ` Missing: ${missing.join("; ")}.` : "";
    return { ...panel, missing, caption: `${shiftNote}${missNote}` };
  }

  // 2. R-T overlay at true values (never shifted)
  function rtOverlay(entries, curves, opts = {}) {
    const missing = [];
    const usable = sortDevices(
      entries.filter((e) => {
        if (!curves[e.id]) {
          missing.push(`${e.id}: missing curve`);
          return false;
        }
        return true;
      })
    );
    if (!usable.length) return { svg: "", colors: [], missing, caption: "No R-T curves available." };
    const d = panelDims(opts.size ?? "full", opts);
    const [x0, x1] = extent(usable.map((e) => curves[e.id].x));
    const [y0Raw, y1Raw] = extent(usable.map((e) => curves[e.id].y));
    const pad = (y1Raw - y0Raw || 1) * 0.06;
    const frame = frameAndTicks(d, Math.min(0, x0), x1, y0Raw - pad, y1Raw + pad, {
      xLabel: "T (K)",
      yLabel: opts.yLabel ?? "R_xx (Ω)",
    });
    const body = [frame.svg];
    const colors = [];
    usable.forEach((e, i) => {
      const color = SERIES[i % SERIES.length];
      colors.push(color);
      const c = curves[e.id];
      body.push(`<path data-id="${esc(e.id)}" d="${polylinePath(c.x, c.y, frame.toX, frame.toY)}" fill="none" stroke="${color}" stroke-width="${d.small ? 1.1 : 1.4}"/>`);
    });
    const missNote = missing.length ? ` Missing: ${missing.join("; ")}.` : "";
    return {
      svg: wrapSvg(d.w, d.h, body.join(""), "R-T overlay"),
      colors,
      missing,
      width: d.w,
      height: d.h,
      caption: `True values, unshifted.${missNote}`,
    };
  }

  // 3. MR in % stacked using SpinLab-precomputed curves[id].mr (falls back to recorded resistance when unavailable)
  function mrStack(entries, curves, opts = {}) {
    const missing = [];
    const usable = entries
      .filter((e) => {
        if (!curves[e.id]) {
          missing.push(`${e.id}: missing curve`);
          return false;
        }
        return true;
      })
      .sort((a, b) => (a.temperatureK ?? Infinity) - (b.temperatureK ?? Infinity));
    if (!usable.length) return { svg: "", offsets: [], colors: [], missing, caption: "No MR curves available." };
    const allPrecomputed = usable.every((e) => {
      const c = curves[e.id];
      return Array.isArray(c.mr) && c.mr.length === c.x.length;
    });
    const anyFallback = !allPrecomputed;
    const tColors = temperatureColors(usable.map((e) => e.temperatureK));
    // Never mix % and raw Ω on one axis: if any curve lacks precomputed MR (%), show recorded Ω for all curves.
    const items = usable.map((e) => {
      const c = curves[e.id];
      return {
        id: e.id,
        label: formatTemp(e.temperatureK),
        curve: { x: c.x, y: anyFallback ? c.y : c.mr },
        color: tColors.get(e.temperatureK) ?? SERIES[0],
      };
    });
    const panel = renderStackPanel(items, {
      ...opts,
      yUnit: anyFallback ? "Ω" : "%",
      yFactor: 1,
      yLabel: anyFallback ? "R_xx (Ω)" : "MR (%)",
      ariaLabel: anyFallback ? "MR recorded resistance" : "MR percent stacked",
    });
    const note = anyFallback
      ? "Precomputed MR (%) unavailable for one or more curves; showing recorded resistance."
      : usable.length > 1
        ? "MR (%) computed by SpinLab, curves shifted vertically (Gap 0.3)."
        : "MR (%) computed by SpinLab, unshifted.";
    const missNote = missing.length ? ` Missing: ${missing.join("; ")}.` : "";
    return { ...panel, fallback: anyFallback, missing, caption: `${note}${missNote}` };
  }

  // 4. Rotation (XY / YZ / XZ): plane-isolated, field-tolerance merged, 3 scenarios & vertical/horizontal layouts
  function xyRotation(entries, curves, opts = {}) {
    const missing = [];
    const withCurves = (entries ?? [])
      .filter((e) => curves[e.id] && (e.geometry === "rxx" || e.geometry === "rxy"))
      .map((e) => ({ entry: e, planeInfo: rotationPlane(e) }));
    const availablePlanes = ROT_PLANES.filter((p) => withCurves.some((x) => x.planeInfo.plane === p));
    const reqPlane = typeof opts.plane === "string" ? opts.plane.trim().toUpperCase() : "";
    const activePlane = ROT_PLANES.includes(reqPlane) ? reqPlane : (availablePlanes[0] ?? "XY");
    const planeItems = withCurves.filter((x) => x.planeInfo.plane === activePlane);
    const hasDefaultedPlane = planeItems.some((x) => x.planeInfo.defaulted);
    const activeEntries = planeItems.map((x) => x.entry);

    const rxx = activeEntries.filter((e) => e.geometry === "rxx");
    const rxy = activeEntries.filter((e) => e.geometry === "rxy");
    if (!rxx.length) missing.push("Rxx panel: missing or unlabelled channel");
    if (!rxy.length) missing.push("Rxy panel: missing or unlabelled channel");
    const panels = [
      { key: "rxx", list: rxx, label: "Rxx (Ω)" },
      { key: "rxy", list: rxy, label: "Rxy (Ω)" },
    ].filter((p) => p.list.length > 0);
    if (!panels.length) {
      return {
        svg: "",
        panelSvgs: { rxx: "", rxy: "" },
        panels: [],
        plane: activePlane,
        availablePlanes,
        mode: "temperature",
        conditionText: "",
        missing,
        caption: `No ${activePlane} rotation curves available. ${missing.join("; ")}.`,
      };
    }

    // Merge magnetic fields by formatted significant-figure string before scenario detection.
    const temps = [...new Set(activeEntries.map((e) => e.temperatureK).filter((t) => Number.isFinite(t)))].sort((a, b) => a - b);
    const mergedFields = new Map();
    for (const e of activeEntries) {
      const fk = fieldKey(e.fieldT);
      if (fk && !mergedFields.has(fk)) mergedFields.set(fk, e.fieldT);
    }
    const fieldPairs = [...mergedFields.entries()].sort((a, b) => a[1] - b[1]);
    const fieldKeys = fieldPairs.map(([k]) => k);
    const deviceNames = [...new Set(activeEntries.map((e) => String(e.device ?? "").trim()).filter(Boolean))];
    const sortedDevices = sortDevices(deviceNames.map((d) => ({ device: d }))).map((x) => x.device);

    const mode = temps.length <= 1 && mergedFields.size > 1
      ? "field"
      : temps.length <= 1 && mergedFields.size <= 1 && sortedDevices.length > 1
        ? "device"
        : "temperature";

    const tempPart = temps.length === 1
      ? formatTemp(temps[0])
      : temps.length > 1
        ? `${formatTemp(temps[0])}–${formatTemp(temps[temps.length - 1])}`
        : "";
    const fieldPart = fieldKeys.length === 1
      ? fieldKeys[0]
      : fieldKeys.length > 1
        ? `${fieldKeys[0]}–${fieldKeys[fieldKeys.length - 1]}`
        : "";
    const conditionText = [tempPart, fieldPart].filter(Boolean).join(" · ");

    const fieldRep = (e) => {
      const fk = fieldKey(e.fieldT);
      return fk ? mergedFields.get(fk) : Infinity;
    };
    const fieldColors = temperatureColors(fieldPairs.map(([, v]) => v));
    const tempColors = temperatureColors(temps);
    const devColors = new Map(sortedDevices.map((d, i) => [d, SERIES[i % SERIES.length]]));

    const small = (opts.size ?? "full") === "small";
    const layout = opts.layout === "horizontal" ? "horizontal" : "vertical";
    const isHorizontal = layout === "horizontal";
    const panelW = opts.width ?? (small ? (isHorizontal ? 200 : 320) : 440);
    const maxCurves = Math.max(1, ...panels.map((p) => p.list.length));
    const panelH = opts.panelHeight ?? (small ? (isHorizontal ? 150 : 120) : mode === "field" ? 210 : Math.max(210, 64 + maxCurves * 38));
    const gap = small ? (isHorizontal ? 12 : 8) : 20;

    const panelSvgs = { rxx: "", rxy: "" };
    const out = [];
    panels.forEach((p, idx) => {
      const ordered = [...p.list].sort((a, b) => {
        if (mode === "field") return fieldRep(a) - fieldRep(b);
        if (mode === "device") {
          const sa = sortedDevices.indexOf(String(a.device ?? "").trim());
          const sb = sortedDevices.indexOf(String(b.device ?? "").trim());
          return (sa < 0 ? 999 : sa) - (sb < 0 ? 999 : sb);
        }
        const td = (a.temperatureK ?? Infinity) - (b.temperatureK ?? Infinity);
        if (td !== 0) return td;
        const sa = sortedDevices.indexOf(String(a.device ?? "").trim());
        const sb = sortedDevices.indexOf(String(b.device ?? "").trim());
        return (sa < 0 ? 999 : sa) - (sb < 0 ? 999 : sb);
      });
      const showBottomXLabel = !small && (isHorizontal || idx === panels.length - 1);
      const d = {
        small,
        w: panelW,
        h: panelH,
        left: small ? 6 : 60,
        right: small ? 6 : 16,
        top: small ? 4 : 12,
        bottom: small ? 4 : showBottomXLabel ? 38 : 16,
      };
      const offsets = mode === "field" ? ordered.map(() => 0) : stackOffsets(ordered.map((e) => curves[e.id]), STACK_GAP);
      const [y0Raw, y1Raw] = extent(ordered.map((e, i) => curves[e.id].y.map((v) => v + offsets[i])));
      const pad = (y1Raw - y0Raw || 1) * 0.1;
      const frame = frameAndTicks(d, 0, 360, y0Raw - pad * 0.5, y1Raw + pad * (ordered.length > 1 ? 1.25 : 1.0), {
        xTicks: [0, 90, 180, 270, 360],
        xLabel: showBottomXLabel ? "φ (deg)" : "",
        yLabel: p.label,
      });
      const inner = [frame.svg];
      const tempCounts = new Map();
      if (mode === "temperature") {
        ordered.forEach((e) => {
          const tk = Number.isFinite(e.temperatureK) ? e.temperatureK : "?";
          tempCounts.set(tk, (tempCounts.get(tk) ?? 0) + 1);
        });
      }
      const seenFieldLabels = new Set();
      const pendingLabels = [];
      ordered.forEach((e, i) => {
        let color;
        if (mode === "field") color = fieldColors.get(fieldRep(e)) ?? SERIES[i % SERIES.length];
        else if (mode === "device") color = devColors.get(String(e.device ?? "").trim()) ?? SERIES[i % SERIES.length];
        else color = tempColors.get(e.temperatureK) ?? SERIES[i % SERIES.length];
        const c = curves[e.id];
        const sy = c.y.map((v) => v + offsets[i]);
        inner.push(`<path data-id="${esc(e.id)}" d="${polylinePath(c.x, sy, frame.toX, frame.toY)}" fill="none" stroke="${color}" stroke-width="${small ? 1.1 : 1.35}"/>`);
        if (!small) {
          let text = "";
          if (mode === "field") {
            text = fieldKey(e.fieldT) ?? "? T";
            if (seenFieldLabels.has(text)) return;
            seenFieldLabels.add(text);
          } else if (mode === "device") {
            text = formatDevice(e.device);
          } else {
            const tk = Number.isFinite(e.temperatureK) ? e.temperatureK : "?";
            const base = formatTemp(e.temperatureK);
            const dev = formatDevice(e.device);
            text = (tempCounts.get(tk) ?? 0) > 1 && dev ? `${base} ${dev}` : base;
          }
          if (!text) return;
          // Anchor at the point closest to φ = 360° (largest finite angle).
          let endIdx = 0;
          for (let k = 1; k < c.x.length; k += 1) {
            if (Number.isFinite(c.x[k]) && (!Number.isFinite(c.x[endIdx]) || c.x[k] > c.x[endIdx])) endIdx = k;
          }
          pendingLabels.push({ x: frame.toX(c.x[endIdx]) - 4, y: frame.toY(sy[endIdx]), text });
        }
      });
      if (pendingLabels.length) {
        pendingLabels.sort((a, b) => b.y - a.y);
        const minY = d.top + 10;
        const maxY = d.h - d.bottom - 4;
        let lastY = Infinity;
        for (const lbl of pendingLabels) {
          const clamped = Math.max(minY, Math.min(maxY, lbl.y));
          const placedY = Math.max(minY, Math.min(clamped, lastY - 10));
          inner.push(endLabel(lbl.x, placedY, lbl.text));
          lastY = placedY;
        }
      }
      const panelSvgContent = inner.join("");
      panelSvgs[p.key] = wrapSvg(panelW, panelH, panelSvgContent, `${activePlane} rotation ${p.key.toUpperCase()}`);
      const tx = isHorizontal ? idx * (panelW + gap) : 0;
      const ty = isHorizontal ? 0 : idx * (panelH + gap);
      out.push(`<g transform="translate(${tx} ${ty})">${panelSvgContent}</g>`);
    });

    const totalW = isHorizontal ? panels.length * panelW + (panels.length - 1) * gap : panelW;
    const totalH = isHorizontal ? panelH : panels.length * panelH + (panels.length - 1) * gap;
    const modeNote = mode === "field"
      ? "Fields overlaid."
      : mode === "device"
        ? "Devices stacked (Gap 0.3, 0° first, wafer separated)."
        : "Temperatures stacked (Gap 0.3).";
    const planeNote = hasDefaultedPlane ? " Unlabelled legacy files defaulted to XY." : "";
    const missNote = missing.length ? ` Missing: ${missing.join("; ")}.` : "";
    const headParts = [`${activePlane} rotation`, conditionText].filter(Boolean).join(" · ");
    return {
      svg: wrapSvg(totalW, totalH, out.join(""), `${activePlane} rotation`),
      panelSvgs,
      panels: panels.map((p) => p.key),
      plane: activePlane,
      availablePlanes,
      mode,
      conditionText,
      missing,
      width: totalW,
      height: totalH,
      caption: `${headParts} · ${modeNote}${planeNote}${missNote}`,
    };
  }

  const REPEAT_SHADES = [
    ["#FFFFFF", 0],
    ["#FFFFFF", 0.5],
    ["#000000", 0.4],
    ["#FFFFFF", 0.25],
    ["#000000", 0.2],
  ];

  function blendHex(hexA, hexB, ratio) {
    const [r0, g0, b0] = hexToRgb(hexA);
    const [r1, g1, b1] = hexToRgb(hexB);
    const t = Math.max(0, Math.min(1, ratio));
    return rgbToHex(r0 + (r1 - r0) * t, g0 + (g1 - g0) * t, b0 + (b1 - b0) * t);
  }

  /** Repeat sweep shading matching specs/05_PLOT_RULES.md (#1 base, #2 lighter, #3 darker, ...). */
  function repeatShade(color, repeat) {
    const [toward, ratio] = REPEAT_SHADES[(Math.max(repeat || 1, 1) - 1) % REPEAT_SHADES.length];
    return ratio > 0 ? blendHex(color, toward, ratio) : color.toUpperCase();
  }

  function deviceColor(device, allDevices = []) {
    const ordered = [...new Set(allDevices.filter((d) => typeof d === "string" && d.length > 0))].sort((a, b) => {
      const a0 = a === "0deg" || angleOf(a) === 0;
      const b0 = b === "0deg" || angleOf(b) === 0;
      if (a0 !== b0) return a0 ? -1 : 1;
      const aa = angleOf(a);
      const bb = angleOf(b);
      if (aa !== null && bb !== null) return aa - bb;
      if (aa !== null) return -1;
      if (bb !== null) return 1;
      return a.localeCompare(b, "en", { numeric: true });
    });
    const idx = ordered.indexOf(device);
    return SERIES[(idx >= 0 ? idx : 0) % SERIES.length];
  }

  // 5. 1ω, 2ω, 3ω loops of one temperature & current, devices overlaid, one panel per harmonic
  function harmonicsByAngle(entries, curves, opts = {}) {
    const missing = [];
    const targetGroupID = opts.conditionGroupID;
    const targetT = opts.temperatureK;
    const targetI = opts.currentMA;
    const targetF = opts.frequencyHz;
    const harmonics = Array.isArray(opts.harmonics) && opts.harmonics.length ? opts.harmonics : [1, 2, 3];
    const filtered = entries.filter((e) => {
      if (!isSignalComponent(e)) return false;
      if (targetGroupID !== undefined) {
        if (e.conditionGroupID !== targetGroupID) return false;
      } else {
        if (targetT !== undefined && e.temperatureK !== targetT) return false;
        if (targetI !== undefined && !sameCurrent(e.currentMA, targetI)) return false;
        if (targetF !== undefined && !sameFrequency(e.frequencyHz, targetF)) return false;
      }
      return Boolean(curves[e.id]);
    });
    const panels = [];
    const colorDevices = Array.isArray(opts.allDevices) && opts.allDevices.length
      ? opts.allDevices
      : filtered.map((e) => e.device);
    const small = (opts.size ?? "full") === "small";
    const pw = opts.panelWidth ?? (small ? 120 : 280);
    const ph = opts.height ?? (small ? 96 : 220);
    const gap = small ? 6 : 12;

    const tickFontSize = opts.tickFontSize;
    const labelFontSize = opts.labelFontSize;
    const largeText = !small && ((tickFontSize ?? 0) >= 14 || (labelFontSize ?? 0) >= 14);
    const svgParts = [];
    const points = opts.returnPoints ? [] : null;
    let lastUnit = "Ω";
    let lastBaseUnit = "Ω";
    harmonics.forEach((h) => {
      const list = sortDevices(filtered.filter((e) => e.harmonic === h));
      if (!list.length) {
        missing.push(`${h}ω panel: not measured`);
        return;
      }
      const xOffset = panels.length * (pw + gap);
      panels.push(h);
      const d = small
        ? { small, w: pw, h: ph, left: 4, right: 4, top: 4, bottom: 4 }
        : largeText
          ? { small, w: pw, h: ph, left: 76, right: 14, top: 14, bottom: 48 }
          : { small, w: pw, h: ph, left: 62, right: 10, top: 12, bottom: 38 };
      const disp = list.map((e) => ({ e, c: toDisplayCurve(e, curves[e.id]) }));
      const [x0Raw, x1Raw] = extent(disp.map(({ c }) => c.x));
      const xInfo = formatFieldUnit(Math.max(Math.abs(x0Raw), Math.abs(x1Raw)));
      const yAll = disp.flatMap(({ c }) => c.y);
      const baseUnit = disp.some(({ c }) => c.baseUnit === "V") ? "V" : "Ω";
      const yInfo = formatSignalUnit(Math.max(Math.abs(Math.min(...yAll)), Math.abs(Math.max(...yAll))), baseUnit);
      lastUnit = yInfo.unit;
      lastBaseUnit = baseUnit;
      const [y0, y1] = extent(disp.map(({ c }) => c.y.map((v) => v * yInfo.factor)));
      const pad = (y1 - y0 || 1) * 0.08;
      const frame = frameAndTicks(d, x0Raw * xInfo.factor, x1Raw * xInfo.factor, y0 - pad, y1 + pad, {
        xZero: true,
        yZero: true,
        xLabel: `μ₀H (${xInfo.unit})`,
        yLabel: opts.yLabel ?? (baseUnit === "V" ? `Signal (${yInfo.unit})` : `${h}ω R_xy (${yInfo.unit})`),
        tickFontSize,
        labelFontSize,
      });
      const inner = [frame.svg];
      disp.forEach(({ e, c }) => {
        const stroke = repeatShade(deviceColor(e.device, colorDevices), e.repeat);
        const rep = Number.isFinite(e.repeat) ? e.repeat : 0;
        const scaledX = c.x.map((v) => v * xInfo.factor);
        const scaledY = c.y.map((v) => v * yInfo.factor);
        const pathD = polylinePath(scaledX, scaledY, frame.toX, frame.toY);
        if (opts.interactiveAngles) {
          const parsedAngle = angleOf(e.device);
          const angleAttr = parsedAngle !== null ? String(parsedAngle) : String(e.device ?? "");
          inner.push(`<path class="ov-line" data-id="${esc(e.id)}" data-device="${esc(e.device ?? "")}" data-angle="${esc(angleAttr)}" data-repeat="${rep}" d="${pathD}" fill="none" stroke="${stroke}" stroke-width="${small ? 1.0 : 1.3}"/>`);
          inner.push(`<path class="ov-hit" data-angle="${esc(angleAttr)}" d="${pathD}"/>`);
        } else {
          inner.push(`<path data-id="${esc(e.id)}" data-device="${esc(e.device ?? "")}" data-repeat="${rep}" d="${pathD}" fill="none" stroke="${stroke}" stroke-width="${small ? 1.0 : 1.3}"/>`);
        }
        if (points) {
          const parsedAngle = angleOf(e.device);
          const angleVal = parsedAngle !== null ? parsedAngle : e.device;
          for (let i = 0; i < c.x.length; i += 1) {
            if (!Number.isFinite(c.x[i]) || !Number.isFinite(c.y[i])) continue;
            points.push({
              angle: angleVal,
              field: c.x[i],
              signal: c.y[i],
              x: xOffset + frame.toX(scaledX[i]),
              y: frame.toY(scaledY[i]),
            });
          }
        }
      });
      svgParts.push(`<g transform="translate(${xOffset} 0)">${inner.join("")}</g>`);
    });
    if (!panels.length) return { svg: "", panels: [], missing, unit: lastUnit, baseUnit: lastBaseUnit, ...(points ? { points } : {}), caption: `No harmonic loops available. ${missing.join("; ")}.` };
    const totalW = panels.length * pw + (panels.length - 1) * gap;
    const missNote = missing.length ? ` Missing: ${missing.join("; ")}.` : "";
    return { svg: wrapSvg(totalW, ph, svgParts.join(""), "1ω, 2ω, 3ω loops by angle"), panels, missing, unit: lastUnit, baseUnit: lastBaseUnit, ...(points ? { points } : {}), width: totalW, height: ph, caption: `1ω X, 2ω Y, 3ω X overlaid by device.${missNote}` };
  }

  // 6. 1ω, 2ω, 3ω loops against temperature, one panel per harmonic, each stacked
  function harmonicsByTemperature(entries, curves, opts = {}) {
    const missing = [];
    const targetDev = opts.device;
    const targetExcitationGroupID = opts.excitationGroupID;
    const targetI = opts.currentMA;
    const targetF = opts.frequencyHz;
    const filtered = entries.filter((e) => {
      if (!isSignalComponent(e)) return false;
      if (targetDev !== undefined && e.device !== targetDev) return false;
      if (targetExcitationGroupID !== undefined) {
        if (e.excitationGroupID !== targetExcitationGroupID) return false;
      } else {
        if (targetI !== undefined && !sameCurrent(e.currentMA, targetI)) return false;
        if (targetF !== undefined && !sameFrequency(e.frequencyHz, targetF)) return false;
      }
      return Boolean(curves[e.id]);
    });
    const allColors = temperatureColors(filtered.map((e) => e.temperatureK));
    const small = (opts.size ?? "full") === "small";
    const pw = opts.panelWidth ?? (small ? 120 : 280);
    const maxCount = Math.max(1, ...[1, 2, 3].map((h) => filtered.filter((e) => e.harmonic === h).length));
    const ph = opts.height ?? (small ? 110 : Math.max(260, 80 + maxCount * 42));
    const gap = small ? 6 : 12;
    const panels = [];
    const svgParts = [];
    [1, 2, 3].forEach((h) => {
      const list = filtered.filter((e) => e.harmonic === h).sort((a, b) => (a.temperatureK ?? Infinity) - (b.temperatureK ?? Infinity));
      if (!list.length) {
        missing.push(`${h}ω panel: not measured`);
        return;
      }
      const xOffset = panels.length * (pw + gap);
      panels.push(h);
      const disp = list.map((e) => ({ e, c: toDisplayCurve(e, curves[e.id]) }));
      const baseUnit = disp.some(({ c }) => c.baseUnit === "V") ? "V" : "Ω";
      const items = disp.map(({ e, c }) => ({
        id: e.id,
        label: formatTemp(e.temperatureK),
        curve: { x: c.x, y: c.y },
        color: allColors.get(e.temperatureK) ?? SERIES[0],
      }));
      const p = renderStackPanel(items, {
        size: small ? "small" : "full",
        width: pw,
        height: ph,
        baseUnit,
        yName: `${h}ω R_xy`,
        markerId: `slcf-ht-${h}`,
      });
      const inner = p.svg.replace(/^<svg[^>]*>/, "").replace(/<\/svg>$/, "");
      svgParts.push(`<g transform="translate(${xOffset} 0)">${inner}</g>`);
    });
    if (!panels.length) return { svg: "", panels: [], missing, caption: `No harmonic temperature stacks available. ${missing.join("; ")}.` };
    const totalW = panels.length * pw + (panels.length - 1) * gap;
    const missNote = missing.length ? ` Missing: ${missing.join("; ")}.` : "";
    return { svg: wrapSvg(totalW, ph, svgParts.join(""), "1ω, 2ω, 3ω loops against temperature"), panels, missing, width: totalW, height: ph, caption: `Temperatures stacked (Gap 0.3).${missNote}` };
  }

  // 7. Signed value vs device angle with polar plot beside it (requires >= 3 angles).
  // `opts.infer` defaults to false; when true, opposite directions not measured are added dashed (2w flips sign).
  function angleDependenceWithPolar(points, opts = {}) {
    const measured = (points ?? []).filter((p) => Number.isFinite(p.angle) && Number.isFinite(p.value)).sort((a, b) => a.angle - b.angle);
    if (measured.length < 3) {
      return { svg: "", caption: "Needs at least three angles to draw angle dependence and polar plot." };
    }
    const known = new Set(measured.map((p) => ((p.angle % 360) + 360) % 360));
    const inferred = opts.infer === true
      ? measured
          .map((p) => ({
            angle: (((p.angle + 180) % 360) + 360) % 360,
            value: opts.harmonic === 2 ? -p.value : p.value,
            inferred: true,
          }))
          .filter((p) => !known.has(p.angle))
      : [];
    const valid = [...measured.map((p) => ({ ...p, inferred: false })), ...inferred].sort((a, b) => a.angle - b.angle);
    const small = (opts.size ?? "full") === "small";
    const leftW = small ? 110 : 280;
    const polarW = small ? 96 : 190;
    const gap = small ? 6 : 16;
    const h = opts.height ?? (small ? 96 : 210);
    const totalW = leftW + gap + polarW;

    const d = { small, w: leftW, h, left: small ? 4 : 62, right: small ? 4 : 10, top: small ? 4 : 12, bottom: small ? 4 : 38 };
    const [rawY0, rawY1] = extent([valid.map((p) => p.value)]);
    const yInfo = formatSignalUnit(Math.max(Math.abs(rawY0), Math.abs(rawY1)), opts.unit ?? "Ω");
    const scaledValid = valid.map((p) => ({ angle: p.angle, value: p.value * yInfo.factor, inferred: p.inferred }));
    const [y0Raw, y1Raw] = extent([scaledValid.map((p) => p.value)]);
    const maxAbs = Math.max(Math.abs(y0Raw), Math.abs(y1Raw), 1e-12);
    const pad = maxAbs * 0.2;
    const frame = frameAndTicks(d, 0, 360, Math.min(y0Raw, 0) - pad, Math.max(y1Raw, 0) + pad, {
      xTicks: [0, 90, 180, 270, 360],
      yZero: true,
      xLabel: "Ψ (deg)",
      yLabel: opts.yLabel ?? `${opts.harmonic ? `${opts.harmonic}ω ` : ""}R_AHE (${yInfo.unit})`,
    });
    const parts = [frame.svg];
    if (opts.fitCurve && opts.fitCurve.x.length >= 2) {
      parts.push(`<path d="${polylinePath(opts.fitCurve.x, opts.fitCurve.y.map((v) => v * yInfo.factor), frame.toX, frame.toY)}" fill="none" stroke="${PLUS}" stroke-width="1.3"/>`);
    }
    scaledValid.forEach((p) => {
      if (p.inferred) {
        parts.push(`<circle class="slcf-inferred" data-angle="${esc(p.angle)}" data-sign="${p.value >= 0 ? "plus" : "minus"}" cx="${num(frame.toX(p.angle), 1)}" cy="${num(frame.toY(p.value), 1)}" r="${small ? 2.4 : 3.6}" fill="none" stroke="#6B7280" stroke-width="1.1" stroke-dasharray="2,2"/>`);
      } else {
        parts.push(`<circle cx="${num(frame.toX(p.angle), 1)}" cy="${num(frame.toY(p.value), 1)}" r="${small ? 2.4 : 3.6}" fill="#FFFFFF" stroke="#000000" stroke-width="1.1"/>`);
      }
    });

    // Polar plot of |value| beside signed plot (never alone)
    const cx = leftW + gap + polarW / 2;
    const cy = h / 2;
    const rMax = Math.min(polarW, h) * (small ? 0.38 : 0.36);
    const polar = [
      `<circle cx="${num(cx, 1)}" cy="${num(cy, 1)}" r="${num(rMax, 1)}" fill="none" stroke="#000000" stroke-width="0.9"/>`,
      `<circle cx="${num(cx, 1)}" cy="${num(cy, 1)}" r="${num(rMax * 0.5, 1)}" fill="none" stroke="${ZERO_COLOR}" stroke-width="0.7" stroke-dasharray="2,2"/>`,
      `<line x1="${num(cx - rMax, 1)}" y1="${num(cy, 1)}" x2="${num(cx + rMax, 1)}" y2="${num(cy, 1)}" stroke="${ZERO_COLOR}" stroke-width="0.7"/>`,
      `<line x1="${num(cx, 1)}" y1="${num(cy - rMax, 1)}" x2="${num(cx, 1)}" y2="${num(cy + rMax, 1)}" stroke="${ZERO_COLOR}" stroke-width="0.7"/>`,
    ];
    scaledValid.forEach((p) => {
      const rad = (p.angle * Math.PI) / 180;
      const r = (Math.abs(p.value) / maxAbs) * rMax;
      const px = cx + r * Math.cos(rad);
      const py = cy - r * Math.sin(rad);
      if (p.inferred) {
        const stroke = p.value >= 0 ? PLUS : MINUS;
        polar.push(`<circle class="slcf-inferred" data-angle="${esc(p.angle)}" data-sign="${p.value >= 0 ? "plus" : "minus"}" cx="${num(px, 1)}" cy="${num(py, 1)}" r="${small ? 2.6 : 4}" fill="none" stroke="${stroke}" stroke-width="1.2" stroke-dasharray="2,2"/>`);
      } else if (p.value >= 0) {
        polar.push(`<circle cx="${num(px, 1)}" cy="${num(py, 1)}" r="${small ? 2.6 : 4}" fill="${PLUS}" stroke="${PLUS}" stroke-width="1"/>`);
      } else {
        polar.push(`<circle cx="${num(px, 1)}" cy="${num(py, 1)}" r="${small ? 2.6 : 4}" fill="#FFFFFF" stroke="${MINUS}" stroke-width="1.2"/>`);
      }
    });
    if (!small) {
      polar.push(`<text x="${num(cx + rMax + 4, 1)}" y="${num(cy + 3, 1)}" font-family="${FONT}" font-size="8.5" fill="#000000">0°</text>`);
      polar.push(`<text x="${num(cx, 1)}" y="${num(cy - rMax - 4, 1)}" text-anchor="middle" font-family="${FONT}" font-size="8.5" fill="#000000">90°</text>`);
    }
    const inferNote = inferred.length ? " Inferred half shown dashed (not measured)." : "";
    return {
      svg: wrapSvg(totalW, h, parts.join("") + polar.join(""), "Angle dependence with polar plot"),
      width: totalW,
      height: h,
      caption: (opts.fitCurve ? "Signed values with fit; polar shows |value| (red filled +, blue hollow −)." : "Signed values (no fit); polar shows |value| (red filled +, blue hollow −).") + inferNote,
    };
  }

  // 8. Value against temperature: hollow markers joined by a thin line
  function valueVsTemperature(points, opts = {}) {
    const valid = (points ?? []).filter((p) => Number.isFinite(p.temperatureK) && Number.isFinite(p.value)).sort((a, b) => a.temperatureK - b.temperatureK);
    if (!valid.length) return { svg: "", caption: "No temperature points available." };
    const d = panelDims(opts.size ?? "full", opts);
    const [x0, x1] = extent([valid.map((p) => p.temperatureK)]);
    const [y0Raw, y1Raw] = extent([valid.map((p) => p.value)]);
    const pad = (y1Raw - y0Raw || Math.abs(y1Raw) || 1) * 0.12;
    const frame = frameAndTicks(d, Math.min(0, x0), x1 + (x1 - x0) * 0.05 || 1, y0Raw - pad, y1Raw + pad, {
      yZero: y0Raw < 0 && y1Raw > 0,
      xLabel: "T (K)",
      yLabel: opts.label ?? "Value",
    });
    const color = opts.color ?? SERIES[0];
    const pts = valid.map((p) => `${num(frame.toX(p.temperatureK), 1)},${num(frame.toY(p.value), 1)}`).join(" ");
    const parts = [frame.svg, `<polyline points="${pts}" fill="none" stroke="${color}" stroke-width="${d.small ? 1 : 1.2}"/>`];
    valid.forEach((p) => {
      parts.push(`<circle cx="${num(frame.toX(p.temperatureK), 1)}" cy="${num(frame.toY(p.value), 1)}" r="${d.small ? 2.4 : 3.8}" fill="#FFFFFF" stroke="${color}" stroke-width="1.1"/>`);
    });
    return { svg: wrapSvg(d.w, d.h, parts.join(""), "Value against temperature"), width: d.w, height: d.h, caption: "Hollow markers joined by a thin line." };
  }

  // 9. I-V with SpinLab-precomputed black dashed linear fit (never computed in JS)
  function ivWithFit(curve, opts = {}) {
    if (!curve || !curve.x || curve.x.length < 2) return { svg: "", fit: null, caption: "No I-V curve available." };
    const fit = opts.fit && Number.isFinite(opts.fit.slope) && Number.isFinite(opts.fit.intercept)
      ? { slope: opts.fit.slope, intercept: opts.fit.intercept }
      : null;
    const d = panelDims(opts.size ?? "full", opts);
    const [x0, x1] = extent([curve.x]);
    const [y0Raw, y1Raw] = extent([curve.y]);
    const pad = (y1Raw - y0Raw || 1) * 0.08;
    const frame = frameAndTicks(d, x0, x1, y0Raw - pad, y1Raw + pad, {
      xZero: x0 < 0 && x1 > 0,
      yZero: y0Raw < 0 && y1Raw > 0,
      xLabel: `I (${opts.xUnit ?? "mA"})`,
      yLabel: `V (${opts.yUnit ?? "V"})`,
    });
    const parts = [frame.svg];
    if (fit) {
      parts.push(
        `<line x1="${num(frame.toX(x0), 1)}" y1="${num(frame.toY(fit.slope * x0 + fit.intercept), 1)}" x2="${num(frame.toX(x1), 1)}" y2="${num(frame.toY(fit.slope * x1 + fit.intercept), 1)}" stroke="#000000" stroke-width="${d.small ? 1 : 1.2}" stroke-dasharray="4,3"/>`
      );
    }
    const stride = Math.max(1, Math.floor(curve.x.length / 40));
    for (let i = 0; i < curve.x.length; i += stride) {
      parts.push(`<circle cx="${num(frame.toX(curve.x[i]), 1)}" cy="${num(frame.toY(curve.y[i]), 1)}" r="${d.small ? 1.8 : 3.2}" fill="#FFFFFF" stroke="${SERIES[0]}" stroke-width="1"/>`);
    }
    const slopeText = fit ? ` SpinLab fit slope = ${fit.slope.toPrecision(3)} ${opts.yUnit ?? "V"}/${opts.xUnit ?? "mA"}.` : "";
    return {
      svg: wrapSvg(d.w, d.h, parts.join(""), "I-V with linear fit"),
      fit,
      width: d.w,
      height: d.h,
      caption: fit ? `Recorded points with SpinLab linear fit.${slopeText}` : "Recorded points (linear fit unavailable).",
    };
  }

  /** High-level dispatcher so callers ask for a figure by type without knowing helper names. */
  function renderFigure(request = {}) {
    const { type, entries = [], curves = {}, points = [], curve = null, options = {} } = request;
    let res;
    switch (type) {
      case "ahe": res = aheStack(entries, curves, options); break;
      case "rt": res = rtOverlay(entries, curves, options); break;
      case "mr": res = mrStack(entries, curves, options); break;
      case "rotation": res = xyRotation(entries, curves, options); break;
      case "harmonicsByAngle": res = harmonicsByAngle(entries, curves, options); break;
      case "harmonicsByTemperature": res = harmonicsByTemperature(entries, curves, options); break;
      case "angleDependence": res = angleDependenceWithPolar(points, options); break;
      case "valueVsTemperature": res = valueVsTemperature(points, options); break;
      case "iv": res = ivWithFit(curve, options); break;
      default: throw new Error(`Unknown figure type: ${type}`);
    }
    return { type, ...res };
  }

  window.SpinLabCombinedFigures = {
    STACK_GAP,
    SERIES,
    TEMP_STOPS,
    SIGNAL,
    temperatureColors,
    stackOffsets,
    isSignalComponent,
    sameCurrent,
    formatField,
    formatSignalUnit,
    deviceColor,
    repeatShade,
    rotationPlane,
    rotationPlanes,
    toDisplayCurve,
    aheStack,
    rtOverlay,
    mrStack,
    xyRotation,
    harmonicsByAngle,
    harmonicsByTemperature,
    angleDependenceWithPolar,
    valueVsTemperature,
    ivWithFit,
    renderFigure,
  };
})();
