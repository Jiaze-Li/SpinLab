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

  "frontend MR% and linearFit math are removed (computed by SpinLab)"() {
    assert.equal(F.computeR0, undefined, "computeR0 must be removed from combined-figures.js");
    assert.equal(F.mrPercent, undefined, "mrPercent must be removed from combined-figures.js");
    assert.equal(F.linearFit, undefined, "linearFit must be removed from combined-figures.js");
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
      {
        m10: { ...b10, mr: b10.y.map((v) => ((v - 100) / 100) * 100) },
        m80: { ...b80, mr: b80.y.map((v) => ((v - 100) / 100) * 100) },
      },
      { size: "full" }
    );
    assert.ok(mr.svg.includes("MR (%)"));
    assert.equal(mr.fallback, false);

    const mrNoPrecomputed = F.mrStack(
      [{ id: "m10", temperatureK: 10 }],
      { m10: { x: [-2, 0, 2], y: [100, 101, 102] } },
      { size: "full" }
    );
    assert.equal(mrNoPrecomputed.fallback, true);
    assert.ok(/recorded resistance/i.test(mrNoPrecomputed.caption));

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
      { xUnit: "mA", yUnit: "V", size: "full", fit: { slope: 0.1, intercept: 0 } }
    );
    assert.ok(iv.svg.includes("stroke-dasharray"), "dashed linear fit line");
    approx(iv.fit.slope, 0.1, 1e-9);
    assert.ok(iv.svg.includes("<circle"), "hollow markers");

    const ivNoFit = F.ivWithFit(
      { x: [0, 1, 2, 3], y: [0, 0.1, 0.2, 0.3] },
      { xUnit: "mA", yUnit: "V", size: "full" }
    );
    assert.equal(ivNoFit.fit, null, "must not compute linear fit in frontend");
    assert.equal(ivNoFit.svg.includes("stroke-dasharray"), false, "no dashed fit line when fit absent");
    assert.ok(ivNoFit.svg.includes("<circle"), "still plots recorded points");
  },

  "angleDependenceWithPolar infers opposite half only when requested and flips 2w sign"() {
    const pts = [
      { angle: 0, value: 1.0 },
      { angle: 30, value: -0.5 },
      { angle: 60, value: 0.25 },
      { angle: 180, value: 0.8 },
    ];
    const plainRes = F.angleDependenceWithPolar(pts, { harmonic: 2, unit: "mΩ", size: "full" });
    assert.equal(plainRes.svg.includes("slcf-inferred"), false, "inferred half is off by default");

    const inf2 = F.angleDependenceWithPolar(pts, { harmonic: 2, unit: "mΩ", size: "full", infer: true });
    assert.ok(inf2.svg.includes("slcf-inferred"), "inferred markers shown when infer=true");
    assert.match(inf2.caption, /inferred/i);
    // 0° has measured opposite 180°, so only 30°->210° and 60°->240° are inferred (each appears in signed + polar = 4 nodes).
    assert.equal((inf2.svg.match(/class="slcf-inferred"/g) ?? []).length, 4);
    assert.ok(inf2.svg.includes('data-angle="210"'), "210° inferred");
    assert.ok(inf2.svg.includes('data-angle="240"'), "240° inferred");
    assert.equal(inf2.svg.includes('data-angle="180" class="slcf-inferred"'), false, "never overwrite measured 180°");
    // 2w flips sign: 30° (-0.5) -> 210° (+0.5, red #DC2626), 60° (+0.25) -> 240° (-0.25, blue #2563EB).
    assert.ok(inf2.svg.includes('data-angle="210" data-sign="plus"'));
    assert.ok(inf2.svg.includes('data-angle="240" data-sign="minus"'));

    const inf3 = F.angleDependenceWithPolar(pts, { harmonic: 3, unit: "mΩ", size: "full", infer: true });
    assert.ok(inf3.svg.includes('data-angle="210" data-sign="minus"'), "3w keeps sign");
    assert.ok(inf3.svg.includes('data-angle="240" data-sign="plus"'), "3w keeps sign");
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
    const b10 = makeButterfly(4, 20, 100, 0.3);
    const make = (ts) => {
      const entries = ts.map((t) => ({ id: `m_${t}`, temperatureK: t }));
      const curves = Object.fromEntries(ts.map((t) => [`m_${t}`, { ...b10, mr: b10.y.map((v) => ((v - 100) / 100) * 100) }]));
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
    const bOk = makeButterfly(4, 16, 100, 0.5);
    const mrMixed = F.mrStack(
      [{ id: "ok", temperatureK: 10 }, { id: "nor0", temperatureK: 80 }],
      { ok: { ...bOk, mr: bOk.y.map((v) => ((v - 100) / 100) * 100) }, nor0: { x: [-2, 0, 2], y: [100, 101, 102] } },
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
