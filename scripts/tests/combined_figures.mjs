// Tests for combined-figures.js (specs/05_PLOT_RULES.md#combined-figures) on synthetic data only.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";

const box = { window: {} };
vm.runInNewContext(
  readFileSync(new URL("../../Resources/WebLibraryTemplate/combined-figures.js", import.meta.url), "utf8"),
  box
);
const F = box.window.SpinLabCombinedFigures;

const plain = (v) => JSON.parse(JSON.stringify(v));
const approx = (actual, expected, tol = 1e-9, msg) => {
  assert.ok(Math.abs(actual - expected) <= tol, `${msg ?? ""}: expected ${expected}, got ${actual}`);
};

const makeLoop = (hMax, n, amp, hc = 0.2, offset = 0) => {
  const x = [];
  const y = [];
  for (let i = 0; i <= n; i++) {
    const h = -hMax + (2 * hMax * i) / n;
    x.push(h);
    y.push(offset + amp * Math.tanh((h - hc) / 0.1));
  }
  for (let i = n; i >= 0; i--) {
    const h = -hMax + (2 * hMax * i) / n;
    x.push(h);
    y.push(offset + amp * Math.tanh((h + hc) / 0.1));
  }
  return { x, y };
};

const makeButterfly = (hMax, n, r0 = 100, slope = 0.5) => {
  const x = [];
  const y = [];
  for (let i = 0; i <= n; i++) {
    const h = -hMax + (2 * hMax * i) / n;
    x.push(h);
    y.push(r0 + slope * Math.abs(h));
  }
  for (let i = n; i >= 0; i--) {
    const h = -hMax + (2 * hMax * i) / n;
    x.push(h);
    y.push(r0 + slope * Math.abs(h) + 0.02 * h);
  }
  return { x, y };
};

const tests = {
  "stackOffsets matches uniformGapVertical with gap 0.3"() {
    const c1 = { x: [0, 1], y: [0, 10] }; // min 0, max 10, pp 10
    const c2 = { x: [0, 1], y: [2, 6] };  // min 2, max 6, pp 4
    const c3 = { x: [0, 1], y: [-1, 3] }; // min -1, max 3, pp 4
    const offsets = F.stackOffsets([c1, c2, c3]);
    // P = 10, clear = 3 (default gap = 0.3)
    // offset[0] = 0
    // offset[1] = 0 + 10 - 2 + 3 = 11
    // offset[2] = 11 + 6 - (-1) + 3 = 21
    assert.deepEqual(plain(offsets.map((v) => Number(v.toFixed(6)))), [0, 11, 21]);
    assert.deepEqual(plain(F.stackOffsets([c1], 0.3)), [0]);
    assert.deepEqual(plain(F.stackOffsets([], 0.3)), []);
  },

  "temperatureColors maps sorted temperatures from #1E3A8A to #B91C1C by rank"() {
    const single = F.temperatureColors([50]);
    assert.equal(single.get(50).toUpperCase(), "#1E3A8A");

    const map = F.temperatureColors([150, 10, 80]);
    assert.equal(map.get(10).toUpperCase(), "#1E3A8A");
    assert.equal(map.get(150).toUpperCase(), "#B91C1C");
    // Midpoint (i=1 of 3 -> 0.5) lies between #0891B2 and #059669
    const mid = map.get(80).toUpperCase();
    assert.match(mid, /^#[0-9A-F]{6}$/);
    assert.notEqual(mid, "#1E3A8A");
    assert.notEqual(mid, "#B91C1C");
  },

  "signal filtering allows only 1w X, 2w Y, 3w X and never mixes currents"() {
    const entries = [
      { id: "a", harmonic: 1, component: "x", device: "0deg", temperatureK: 10, currentMA: 0.7 },
      { id: "b", harmonic: 1, component: "y", device: "0deg", temperatureK: 10, currentMA: 0.7 },
      { id: "c", harmonic: 2, component: "x", device: "0deg", temperatureK: 10, currentMA: 0.7 },
      { id: "d", harmonic: 2, component: "y", device: "0deg", temperatureK: 10, currentMA: 0.7 },
      { id: "e", harmonic: 3, component: "x", device: "0deg", temperatureK: 10, currentMA: 0.7 },
      { id: "f", harmonic: 3, component: "y", device: "0deg", temperatureK: 10, currentMA: 0.7 },
    ];
    const allowed = entries.filter((e) => F.isSignalComponent(e));
    assert.deepEqual(allowed.map((e) => e.id), ["a", "d", "e"]);

    const curves = {
      a: makeLoop(2, 20, 1),
      b: makeLoop(2, 20, 1),
      c: makeLoop(2, 20, 1),
      d: makeLoop(2, 20, 0.2),
      e: makeLoop(2, 20, 0.05),
      f: makeLoop(2, 20, 0.05),
    };
    const res = F.harmonicsByAngle([
      ...entries,
      { id: "g", harmonic: 1, component: "x", device: "30deg", temperatureK: 10, currentMA: 2.0 },
    ], { ...curves, g: makeLoop(2, 20, 5) }, { temperatureK: 10, currentMA: 0.7, size: "full" });
    assert.ok(!res.svg.includes("data-id=\"g\""), "different current must not appear in same figure");
    assert.ok(!res.svg.includes("data-id=\"c\""), "2w X must not appear");
    assert.ok(res.svg.includes("data-id=\"d\""), "2w Y must appear");
  },

  "aheStack draws full and small sizes with identical colours, order, offsets, Arial, black text and cold arrows"() {
    const entries = [
      { id: "t150", temperatureK: 150, device: "0deg", test: "AHE" },
      { id: "t10", temperatureK: 10, device: "0deg", test: "AHE" },
      { id: "t80", temperatureK: 80, device: "0deg", test: "AHE" },
    ];
    const curves = {
      t10: makeLoop(2, 20, 0.4),
      t80: makeLoop(2, 20, 0.2),
      t150: makeLoop(2, 20, 0.05),
    };
    const full = F.aheStack(entries, curves, { size: "full" });
    const small = F.aheStack(entries, curves, { size: "small" });

    assert.ok(full.svg.includes("Arial"));
    assert.ok(full.svg.includes("#1E3A8A"));
    assert.ok(full.svg.includes("#B91C1C"));
    assert.ok(full.svg.includes("#9CA3AF"), "zero-field dashed line");
    assert.ok(full.svg.includes("marker-end"), "black field-direction arrows on coldest loop");
    assert.ok(full.svg.includes("10 K") && full.svg.includes("150 K"), "temperature end labels");
    assert.ok(/shifted/i.test(full.caption));
    assert.equal(/<text\b/.test(small.svg), false, "small figure must have zero text elements");
    assert.deepEqual(small.offsets, full.offsets, "identical stack offsets");
    assert.deepEqual(small.colors, full.colors, "identical colours");
  },

  "all remaining figure types render valid full and small SVGs and handle missing data"() {
    const rt = F.rtOverlay(
      [
        { id: "d0", device: "0deg", test: "RT" },
        { id: "d90", device: "90deg", test: "RT" },
      ],
      { d0: { x: [5, 100, 300], y: [50, 80, 120] }, d90: { x: [5, 100, 300], y: [40, 70, 110] } },
      { size: "full" }
    );
    assert.ok(rt.svg.includes("#1F77B4") && rt.svg.includes("#FF7F0E"));
    assert.equal(rt.fallback, undefined);

    const b10 = makeButterfly(4, 20, 100, 0.5);
    const b80 = makeButterfly(4, 20, 100, 0.2);
    const mr = F.mrStack(
      [{ id: "m10", temperatureK: 10 }, { id: "m80", temperatureK: 80 }],
      { m10: { ...b10, mr: b10.y.map((v) => ((v - 100) / 100) * 100) }, m80: { ...b80, mr: b80.y.map((v) => ((v - 100) / 100) * 100) } },
      { size: "full" }
    );
    assert.ok(mr.svg.includes("MR (%)"));

    const mrNoR0 = F.mrStack(
      [{ id: "m10", temperatureK: 10 }],
      { m10: { x: [1, 2, 3], y: [100, 101, 102] } },
      { size: "full" }
    );
    assert.ok(/recorded resistance/i.test(mrNoR0.caption));

    const rot = F.xyRotation(
      [
        { id: "rxx10", geometry: "rxx", temperatureK: 10, fieldT: 8 },
        { id: "rxy10", geometry: "rxy", temperatureK: 10, fieldT: 8 },
      ],
      {
        rxx10: { x: [0, 90, 180, 270, 360], y: [100, 102, 100, 102, 100] },
        rxy10: { x: [0, 90, 180, 270, 360], y: [0, 1, 0, -1, 0] },
      },
      { size: "full" }
    );
    assert.ok(rot.svg.includes("Rxx") || rot.svg.includes("R_xx") || rot.svg.includes("xx"));
    assert.ok(rot.svg.includes("Rxy") || rot.svg.includes("R_xy") || rot.svg.includes("xy"));

    const hTemp = F.harmonicsByTemperature(
      [
        { id: "h1_10", harmonic: 1, component: "x", device: "0deg", temperatureK: 10, currentMA: 0.7 },
        { id: "h1_80", harmonic: 1, component: "x", device: "0deg", temperatureK: 80, currentMA: 0.7 },
        { id: "h3_10", harmonic: 3, component: "x", device: "0deg", temperatureK: 10, currentMA: 0.7 },
      ],
      {
        h1_10: makeLoop(2, 20, 1),
        h1_80: makeLoop(2, 20, 0.5),
        h3_10: makeLoop(2, 20, 0.05),
      },
      { device: "0deg", currentMA: 0.7, size: "full" }
    );
    assert.equal(hTemp.panels.length, 2, "missing 2w panel takes no space");
    assert.ok(/2ω/.test(hTemp.caption), "missing panel named in caption");

    const ang = F.angleDependenceWithPolar(
      [
        { angle: 0, value: 1.0 },
        { angle: 60, value: -0.5 },
        { angle: 120, value: -0.5 },
        { angle: 180, value: 1.0 },
      ],
      { harmonic: 3, unit: "mΩ", size: "full" }
    );
    assert.ok(ang.svg.includes("#DC2626"), "polar positive red");
    assert.ok(ang.svg.includes("#2563EB"), "polar negative blue");
    assert.ok(ang.svg.includes("Ψ"));

    const angTooFew = F.angleDependenceWithPolar([{ angle: 0, value: 1 }, { angle: 60, value: -1 }], { harmonic: 3 });
    assert.equal(angTooFew.svg, "");
    assert.ok(/three angles/i.test(angTooFew.caption));

    const vt = F.valueVsTemperature(
      [
        { temperatureK: 10, value: 0.4 },
        { temperatureK: 80, value: 0.2 },
        { temperatureK: 150, value: 0.05 },
      ],
      { label: "R_AHE (Ω)", size: "full" }
    );
    assert.ok(vt.svg.includes("<circle") && vt.svg.includes("<polyline"));

    const iv = F.ivWithFit(
      { x: [0, 1, 2, 3], y: [0, 0.1, 0.2, 0.3] },
      { xUnit: "mA", yUnit: "V", fit: { slope: 0.1, intercept: 0 }, size: "full" }
    );
    assert.ok(iv.svg.includes("stroke-dasharray"), "dashed linear fit line");
    approx(iv.fit.slope, 0.1, 1e-9);
    assert.ok(iv.svg.includes("<circle"), "hollow markers");
  },

  "lock-in curves centre and convert V to Ohm when currentMA is known, else stay in V"() {
    // 1 mA = 1e-3 A, so 1e-3 V -> 1 Ω; centre 5e-3 V is subtracted first.
    const lockinEntry = { id: "li1", harmonic: 1, component: "x", device: "0deg", temperatureK: 10, currentMA: 1.0, centre: 5e-3 };
    const lockinCurve = { x: [-2, 0, 2], y: [4e-3, 5e-3, 6e-3] };
    const converted = F.toDisplayCurve(lockinEntry, lockinCurve);
    assert.equal(converted.baseUnit, "Ω");
    assert.deepEqual(plain(converted.y.map((v) => Number(v.toFixed(6)))), [-1, 0, 1]);

    // Missing currentMA stays in V (still centred if centre is finite).
    const noCur = { id: "li2", harmonic: 1, component: "x", device: "0deg", temperatureK: 10, currentMA: null, centre: 5e-3 };
    const stayedV = F.toDisplayCurve(noCur, lockinCurve);
    assert.equal(stayedV.baseUnit, "V");
    approx(stayedV.y[0], -1e-3, 1e-12);

    // Bridge curve (component == null) stays in recorded Ω without dividing or centring.
    const bridge = { id: "br1", component: null, device: "wafer", temperatureK: 10, centre: 2.0 };
    const brCurve = { x: [-2, 0, 2], y: [1.5, 2.0, 2.5] };
    const brOut = F.toDisplayCurve(bridge, brCurve);
    assert.equal(brOut.baseUnit, "Ω");
    assert.deepEqual(plain(brOut.y), [1.5, 2.0, 2.5]);
  },

  "renderFigure dispatches all combined figure types and returns consistent result shape"() {
    assert.equal(typeof F.renderFigure, "function");
    const c = makeLoop(2, 16, 0.2);
    const ahe = F.renderFigure({
      type: "ahe",
      entries: [{ id: "a1", temperatureK: 10, device: "wafer", component: null }],
      curves: { a1: c },
      options: { size: "full" },
    });
    assert.ok(ahe.svg.includes("<svg"));
    assert.equal(ahe.type, "ahe");

    const iv = F.renderFigure({
      type: "iv",
      curve: { x: [0, 1, 2], y: [0, 0.1, 0.2] },
      options: { size: "small" },
    });
    assert.ok(iv.svg.includes("<svg"));
    assert.equal(/<text\b/.test(iv.svg), false);

    assert.throws(() => F.renderFigure({ type: "nonexistent" }), /unknown figure type/i);
  },

  "stacked full figures adapt height upward with curve count while small stays compact"() {
    const temps2 = [10, 80];
    const temps8 = [5, 10, 15, 20, 30, 40, 50, 80];
    const make = (ts) => {
      const entries = ts.map((t) => ({ id: `m_${t}`, temperatureK: t }));
      const curves = Object.fromEntries(ts.map((t) => [`m_${t}`, makeButterfly(4, 20, 100, 0.3)]));
      return { entries, curves };
    };
    const two = make(temps2);
    const eight = make(temps8);
    const mr2 = F.mrStack(two.entries, two.curves, { size: "full" });
    const mr8 = F.mrStack(eight.entries, eight.curves, { size: "full" });
    const mr8Small = F.mrStack(eight.entries, eight.curves, { size: "small" });
    assert.ok(mr8.height > mr2.height, `expected 8-curve MR (${mr8.height}) taller than 2-curve (${mr2.height})`);
    assert.ok(mr8.height >= 340, `expected 8-curve MR height >= 340, got ${mr8.height}`);
    assert.equal(mr8Small.height, 120, "small scanning figure stays fixed compact height");
  },

  "mrStack never mixes percent and raw resistance on one axis, and aheStack never mixes V and Ohm"() {
    const mrMixed = F.mrStack(
      [{ id: "ok", temperatureK: 10 }, { id: "nor0", temperatureK: 80 }],
      { ok: makeButterfly(4, 16, 100, 0.5), nor0: { x: [1, 2, 3], y: [100, 101, 102] } },
      { size: "full" }
    );
    assert.equal(mrMixed.fallback, true);
    assert.equal(mrMixed.yUnit, "Ω");
    assert.ok(!mrMixed.svg.includes("MR (%)"));

    const aheMixed = F.aheStack(
      [
        { id: "br", temperatureK: 10, component: null },
        { id: "liV", temperatureK: 80, component: "x", harmonic: 1, currentMA: null },
      ],
      { br: makeLoop(2, 16, 0.5), liV: makeLoop(2, 16, 1e-3) },
      { size: "full" }
    );
    assert.equal(aheMixed.yUnit.endsWith("Ω"), true);
    assert.ok(!aheMixed.svg.includes('data-id="liV"'), "V curve must not share Ω axis");
    assert.ok(/liV/.test(aheMixed.caption), "omitted curve must be named in caption");
  },

  "17-temperature stack grows dynamically beyond 580px with separated, curve-anchored labels"() {
    const temps = Array.from({ length: 17 }, (_, i) => 5 + i * 10);
    const entries = temps.map((t) => ({ id: `t_${t}`, harmonic: 1, component: "x", device: "30deg", temperatureK: t, currentMA: 1.0, centre: 0 }));
    const curves = Object.fromEntries(temps.map((t) => [`t_${t}`, makeLoop(4, 24, 0.2)]));
    const ahe = F.aheStack(entries, curves, { size: "full" });
    assert.ok(ahe.height >= 700, `expected 17-curve AHE height >= 700, got ${ahe.height}`);

    const labelMatches = [...ahe.svg.matchAll(/<text[^>]*y="([0-9.]+)"[^>]*text-anchor="end"[^>]*>(\d+ K)<\/text>/g)];
    assert.equal(labelMatches.length, 17, `expected 17 temperature labels, got ${labelMatches.length}`);
    const ys = labelMatches.map((m) => Number(m[1])).sort((a, b) => a - b);
    for (let i = 1; i < ys.length; i += 1) {
      assert.ok(ys[i] - ys[i - 1] >= 10, `labels too close at ${ys[i - 1]} and ${ys[i]}`);
    }

    const ht = F.harmonicsByTemperature(entries, curves, { device: "30deg", currentMA: 1.0, size: "full" });
    assert.ok(ht.height >= 700, `expected 17-curve harmonicsByTemperature height >= 700, got ${ht.height}`);
  },

  "xyRotation formats field labels to significant figures, deduplicates identical labels, and gives readable panel heights"() {
    const fields = [8.0000203125, 8.0000296875, 7.999931875, 4.0000125];
    const entries = fields.flatMap((f, i) => [
      { id: `rxx_${i}`, geometry: "rxx", temperatureK: 50, fieldT: f },
      { id: `rxy_${i}`, geometry: "rxy", temperatureK: 50, fieldT: f },
    ]);
    const curves = Object.fromEntries(entries.map((e, i) => [e.id, { x: [0, 90, 180, 270, 360], y: [10 + i, 12 + i, 10 + i, 12 + i, 10 + i] }]));
    const rot = F.xyRotation(entries, curves, { size: "full" });
    assert.ok(!/8\.0000|7\.9999|4\.0000/.test(rot.svg), `raw float field label leaked in SVG`);
    assert.ok(rot.svg.includes("8 T"), "expected formatted 8 T label");
    assert.ok(rot.svg.includes("4 T"), "expected formatted 4 T label");
    assert.ok(rot.height >= 400, `expected dual-panel full height >= 400, got ${rot.height}`);
    // Three sweeps at ~8 T must not duplicate "8 T" three times on the same panel.
    const eightMatches = rot.svg.match(/>8 T</g) ?? [];
    assert.equal(eightMatches.length, 2, `expected one '8 T' label per panel (2 total), got ${eightMatches.length}`);

    // Temperature-stacked XY rotation scales height with curve count.
    const tEntries = [10, 30, 50, 80, 120, 160].flatMap((t) => [
      { id: `txx_${t}`, geometry: "rxx", temperatureK: t, fieldT: 8 },
      { id: `txy_${t}`, geometry: "rxy", temperatureK: t, fieldT: 8 },
    ]);
    const tCurves = Object.fromEntries(tEntries.map((e) => [e.id, { x: [0, 90, 180, 270, 360], y: [0, 1, 0, -1, 0] }]));
    const tRot = F.xyRotation(tEntries, tCurves, { size: "full" });
    assert.ok(tRot.height > rot.height, `expected 6-temp stacked XY rotation (${tRot.height}) taller than overlaid (${rot.height})`);
  },

  "xyRotation isolates planes, merges drifted fields, stacks multi-device with wafer separated, and supports horizontal panelSvgs"() {
    // 1. Plane isolation + legacy default to XY
    const mixed = [
      { id: "xy_xx", geometry: "rxx", temperatureK: 80, fieldT: 8, device: "0deg", file: "XY_PN69_80K_8T.dat" },
      { id: "xy_xy", geometry: "rxy", temperatureK: 80, fieldT: 8, device: "0deg", file: "XY_PN69_80K_8T.dat" },
      { id: "leg_xx", geometry: "rxx", temperatureK: 80, fieldT: 8, device: "30deg", file: "legacy_80K_8T.dat" },
      { id: "xz_xx", geometry: "rxx", temperatureK: 80, fieldT: 8, device: "0deg", file: "XZ_PN69_80K_8T.dat" },
      { id: "xz_xy", geometry: "rxy", temperatureK: 80, fieldT: 8, device: "0deg", file: "XZ_PN69_80K_8T.dat" },
    ];
    const mixedCurves = Object.fromEntries(mixed.map((e) => [e.id, { x: [0, 90, 180, 270, 360], y: [10, 12, 10, 8, 10] }]));
    const xyOnly = F.xyRotation(mixed, mixedCurves, { size: "full", plane: "XY" });
    assert.equal(xyOnly.plane, "XY");
    assert.deepEqual(plain(xyOnly.availablePlanes), ["XY", "XZ"]);
    assert.ok(xyOnly.svg.includes('data-id="xy_xx"') && xyOnly.svg.includes('data-id="leg_xx"'));
    assert.ok(!xyOnly.svg.includes('data-id="xz_xx"'), "XZ curve must not mix into XY figure");
    assert.ok(/defaulted to XY/i.test(xyOnly.caption), "legacy unlabelled file must be noted in caption");
    const xzOnly = F.xyRotation(mixed, mixedCurves, { size: "full", plane: "XZ" });
    assert.equal(xzOnly.plane, "XZ");
    assert.ok(xzOnly.svg.includes('data-id="xz_xx"') && !xzOnly.svg.includes('data-id="xy_xx"'));

    // 2. Field-tolerance merging + Scenario 3 (PN69-like multi-device at 80 K · 8 T)
    const devs = [
      ["0deg", 8.00005078125, 839],
      ["30deg", 8.0000296875, 933],
      ["60deg", 8.000021875, 865],
      ["90deg", 8.00005546875, 860],
      ["120deg", 8.0000203125, 890],
      ["240deg", 8.0000375, 865],
      ["wafer", 8.0000265625, 97],
    ];
    const pnEntries = devs.flatMap(([dev, f]) => [
      { id: `${dev}_xx`, geometry: "rxx", temperatureK: 80, fieldT: f, device: dev, plane: "XY" },
      { id: `${dev}_xy`, geometry: "rxy", temperatureK: 80, fieldT: f, device: dev, plane: "XY" },
    ]);
    const pnCurves = {};
    devs.forEach(([dev, , baseR]) => {
      pnCurves[`${dev}_xx`] = { x: [0, 90, 180, 270, 360], y: [baseR - 7, baseR + 7, baseR - 7, baseR + 7, baseR - 7] };
      pnCurves[`${dev}_xy`] = { x: [0, 90, 180, 270, 360], y: [-3, 3, -3, 3, -3] };
    });
    const pn = F.xyRotation(pnEntries, pnCurves, { size: "full", layout: "vertical" });
    assert.equal(pn.mode, "device", "drifted 8.0000x T fields must merge to 8 T and select device mode");
    assert.equal(pn.conditionText, "80 K · 8 T");
    for (const lbl of ["0°", "30°", "60°", "90°", "120°", "240°", "wafer"]) {
      assert.ok(pn.svg.includes(`>${lbl}<`), `expected device label ${lbl}`);
    }
    assert.equal((pn.svg.match(/>8 T</g) ?? []).length, 0, "multi-device mode must label devices, not repeat 8 T");
    // wafer should be last (top) so 0° is first
    assert.ok(pn.svg.indexOf('data-id="0deg_xx"') < pn.svg.indexOf('data-id="wafer_xx"'));

    // 3. Horizontal layout & standalone panelSvgs
    const horiz = F.xyRotation(pnEntries, pnCurves, { size: "small", layout: "horizontal", width: 200, panelHeight: 150 });
    assert.ok(horiz.width > horiz.height, `horizontal rotation (${horiz.width}x${horiz.height}) should be wider than tall`);
    assert.ok(horiz.panelSvgs.rxx.includes("<svg") && horiz.panelSvgs.rxy.includes("<svg"));
    assert.equal(/<text\b/.test(horiz.panelSvgs.rxx), false, "small horizontal panelSvgs have no SVG text");
  },

  "single-panel figures keep comfortable ~4:3 proportions in full and small sizes"() {
    assert.equal(F.computeR0, undefined, "MR/R0 math stays in SpinLab, not frontend JS");
    assert.equal(F.mrPercent, undefined, "MR percent math stays in SpinLab, not frontend JS");
    assert.equal(F.linearFit, undefined, "I-V fit math stays in SpinLab, not frontend JS");
    const rt = F.rtOverlay(
      [{ id: "d0", device: "0deg", test: "RT" }],
      { d0: { x: [5, 100, 300], y: [50, 80, 120] } },
      { size: "full" }
    );
    const ratio = rt.width / rt.height;
    assert.ok(ratio >= 1.0 && ratio <= 1.6, `expected full RT ratio in [1.0, 1.6], got ${ratio}`);
    const rtSmall = F.rtOverlay(
      [{ id: "d0", device: "0deg", test: "RT" }],
      { d0: { x: [5, 100, 300], y: [50, 80, 120] } },
      { size: "small" }
    );
    const sRatio = rtSmall.width / rtSmall.height;
    assert.ok(sRatio >= 1.0 && sRatio <= 1.6, `expected small RT ratio in [1.0, 1.6], got ${sRatio}`);
  },

  "angleDependenceWithPolar scales polar radii accurately across Ω, mΩ, μΩ, mV, and μV (measured and inferred)"() {
    for (const [label, scale, expectedUnit, baseUnit] of [
      ["1 Ω", 1, "Ω", "Ω"],
      ["2 mΩ", 0.002, "mΩ", "Ω"],
      ["5 μΩ", 5e-6, "μΩ", "Ω"],
      ["2 mV", 0.002, "mV", "V"],
      ["200 μV", 2e-4, "μV", "V"],
    ]) {
      const pts = [
        { angle: 0, value: scale },
        { angle: 90, value: -0.5 * scale },
        { angle: 180, value: 0.75 * scale },
      ];
      const fig = F.angleDependenceWithPolar(pts, { unit: baseUnit, harmonic: 3, size: "full", infer: true });
      assert.ok(fig.svg.includes(`3ω R_AHE (${expectedUnit})`), `${label}: expected axis unit ${expectedUnit}`);

      const circles = [...fig.svg.matchAll(/<circle([^>]*)>/g)].map((m) => {
        const attrs = m[1];
        const numAttr = (name) => Number((attrs.match(new RegExp(`${name}="([^"]+)"`)) ?? [])[1]);
        const strAttr = (name) => (attrs.match(new RegExp(`${name}="([^"]+)"`)) ?? [])[1];
        return {
          cx: numAttr("cx"),
          cy: numAttr("cy"),
          r: numAttr("r"),
          strokeWidth: numAttr("stroke-width"),
          isInferred: attrs.includes("slcf-inferred"),
          angle: strAttr("data-angle"),
        };
      });
      const rings = circles.filter((c) => c.r > 20).sort((a, b) => b.r - a.r);
      assert.ok(rings.length >= 2, `${label}: expected polar reference rings`);
      const center = rings[0];
      const rMax = center.r;

      // Polar panel dots sit inside the polar ring region and have r === 4 (full size).
      const polarDots = circles.filter(
        (c) => c.r === 4 && Math.hypot(c.cx - center.cx, c.cy - center.cy) <= rMax + 1
      );
      // 3 measured (0, 90, 180) + 1 inferred (270; 180 and 360/0 already measured).
      assert.equal(polarDots.length, 4, `${label}: expected 3 measured + 1 inferred polar dots, got ${polarDots.length}`);

      const expected = [
        { angle: 0, ratio: 1.0, inferred: false },
        { angle: 90, ratio: 0.5, inferred: false },
        { angle: 180, ratio: 0.75, inferred: false },
        { angle: 270, ratio: 0.5, inferred: true },
      ];
      for (const exp of expected) {
        const rad = (exp.angle * Math.PI) / 180;
        const expX = center.cx + exp.ratio * rMax * Math.cos(rad);
        const expY = center.cy - exp.ratio * rMax * Math.sin(rad);
        const expR = exp.ratio * rMax;
        const match = polarDots.find(
          (d) =>
            d.isInferred === exp.inferred &&
            Math.hypot(d.cx - expX, d.cy - expY) <= 0.6 &&
            Math.abs(Math.hypot(d.cx - center.cx, d.cy - center.cy) - expR) <= 0.6
        );
        assert.ok(
          match,
          `${label} angle ${exp.angle}° (inferred=${exp.inferred}): expected polar dot at (${expX.toFixed(1)}, ${expY.toFixed(1)}) radius ${expR.toFixed(1)}, got ${JSON.stringify(polarDots)}`
        );
      }
    }
  },
  "deviceColor locks 0deg first, repeatShade shades repeats, and harmonicsByAngle renders single panel"() {
    assert.equal(F.deviceColor("0deg", ["-30deg", "30deg", "0deg"]), F.SERIES[0]);
    assert.equal(F.deviceColor("30deg", ["0deg", "30deg", "60deg"]), F.SERIES[1]);
    const base = F.SERIES[0].toUpperCase();
    assert.equal(F.repeatShade(base, 0), base);
    assert.equal(F.repeatShade(base, 1), base);
    assert.notEqual(F.repeatShade(base, 2), base);
    assert.notEqual(F.repeatShade(base, 3), base);
    assert.notEqual(F.repeatShade(base, 2), F.repeatShade(base, 3));

    const entries = [
      { id: "r1", device: "0deg", repeat: 1, harmonic: 3, component: "x", currentMA: 2 },
      { id: "r2", device: "0deg", repeat: 2, harmonic: 3, component: "x", currentMA: 2 },
      { id: "r3", device: "60deg", repeat: 0, harmonic: 3, component: "x", currentMA: 2 },
    ];
    const curves = {
      r1: { x: [-1, 0, 1], y: [-1e-6, 0, 1e-6] },
      r2: { x: [-1, 0, 1], y: [-1.2e-6, 0, 1.2e-6] },
      r3: { x: [-1, 0, 1], y: [-0.8e-6, 0, 0.8e-6] },
    };
    const fig = F.harmonicsByAngle(entries, curves, { harmonics: [3], allDevices: ["0deg", "30deg", "60deg"] });
    assert.equal(fig.panels.length, 1);
    assert.equal(fig.panels[0], 3);
    assert.equal(fig.unit, "μΩ");
    assert.ok(fig.svg.includes("3ω R_xy (μΩ)"));
    assert.ok(fig.svg.includes('data-device="0deg" data-repeat="1"'));
    assert.ok(fig.svg.includes('data-device="0deg" data-repeat="2"'));
    assert.ok(fig.svg.includes('data-device="60deg" data-repeat="0"'));
    assert.ok(fig.svg.includes('fill="#000000"'));
  },
  "harmonicsByAngle supports interactiveAngles, returnPoints, and Signal (V) fallback"() {
    const entries = [
      { id: "v0", device: "0deg", repeat: 1, harmonic: 1, component: "x", currentMA: null, centre: 0.001 },
      { id: "v30", device: "30deg", repeat: 1, harmonic: 1, component: "x", currentMA: null, centre: 0 },
    ];
    const curves = {
      v0: { x: [-0.5, 0.5], y: [0.001, 0.003] },
      v30: { x: [-0.5, 0.5], y: [-0.001, 0.001] },
    };
    const fig = F.harmonicsByAngle(entries, curves, {
      harmonics: [1],
      allDevices: ["0deg", "30deg"],
      panelWidth: 360,
      height: 260,
      interactiveAngles: true,
      returnPoints: true,
    });
    assert.equal(fig.baseUnit, "V");
    assert.equal(fig.unit, "mV");
    assert.ok(fig.svg.includes("Signal (mV)"));
    assert.ok(fig.svg.includes('class="ov-line"'));
    assert.ok(fig.svg.includes('class="ov-hit"'));
    assert.ok(fig.svg.includes('data-angle="0"'));
    assert.ok(fig.svg.includes('data-angle="30"'));
    assert.equal(fig.points.length, 4);
    const p0 = fig.points.find((p) => p.angle === 0 && p.field === 0.5);
    assert.ok(p0);
    assert.ok(Math.abs(p0.signal - 0.002) < 1e-9);
    assert.ok(Number.isFinite(p0.x) && Number.isFinite(p0.y));
  },
};

let passed = 0;
let failed = 0;
for (const [name, fn] of Object.entries(tests)) {
  try {
    fn();
    console.log(`PASS  ${name}`);
    passed += 1;
  } catch (err) {
    console.error(`FAIL  ${name}\n  ${err.message}`);
    failed += 1;
  }
}
console.log(`\n${passed} passed, ${failed} failed`);
if (failed > 0) process.exit(1);
