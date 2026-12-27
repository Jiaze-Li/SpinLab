// Tests for overview-draw.js and overview-large.js unit consistency (small loops vs large plot and pointer readout).
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";

const box = { window: {} };
vm.runInNewContext(
  readFileSync(new URL("../../Resources/WebLibraryTemplate/overview-model.js", import.meta.url), "utf8"),
  box
);
vm.runInNewContext(
  readFileSync(new URL("../../Resources/WebLibraryTemplate/overview-draw.js", import.meta.url), "utf8"),
  box
);
const D = box.window.SpinLabOverviewDraw;

const approx = (actual, expected, tol = 1e-6, msg = "") => {
  assert.ok(Math.abs(actual - expected) <= tol, `${msg}: expected ${expected}, got ${actual}`);
};

const parseFirstPathCoords = (svg) => {
  const m = svg.match(/<path class="ov-line[^"]*"[^>]*d="([^"]+)"/);
  assert.ok(m, "expected an ov-line path in SVG");
  return [...m[1].matchAll(/[ML](-?[\d.]+) (-?[\d.]+)/g)].map((p) => ({
    x: Number(p[1]),
    y: Number(p[2]),
  }));
};

const tests = {
  "loops() and large() normalize lock-in V to Ω consistently when currentMA is known"() {
    const harmonic = {
      angles: [
        {
          angle: 0,
          loops: [
            { id: "s1/1", currentMA: 1.0, centre: 0.001, unit: "Ω" },
          ],
        },
      ],
    };
    const curves = {
      "s1/1": { x: [-1, 1], y: [0.001, 0.003] },
    };

    const small = D.loops(harmonic, curves, false);
    assert.ok(small.note.includes("Ω"), `small plot note should use Ω, got: ${small.note}`);
    assert.ok(small.note.includes("±2 Ω"), `small plot note should show ±2 Ω, got: ${small.note}`);

    const centered = D.large(harmonic, curves, false, 400, 300);
    assert.equal(centered.unit, "Ω", "large() should return unit Ω when currentMA is known");
    assert.ok(centered.svg.includes("R (Ω)"), `large() Y-axis label should show R (Ω), got SVG: ${centered.svg}`);
    assert.ok(!centered.svg.includes("Signal ("), "large() should not label Ω plot as Signal (V)");
    assert.equal(centered.points.length, 2);
    approx(centered.points[0].signal, 0, 1e-9, "centered first point in Ω");
    approx(centered.points[1].signal, 2, 1e-9, "centered second point in Ω");

    // Verify rendered SVG path matches scaled pixel coordinates from points.
    const coords = parseFirstPathCoords(centered.svg);
    assert.equal(coords.length, 2);
    approx(coords[0].x, centered.points[0].x, 0.2, "centered path x0");
    approx(coords[0].y, centered.points[0].y, 0.2, "centered path y0");
    approx(coords[1].x, centered.points[1].x, 0.2, "centered path x1");
    approx(coords[1].y, centered.points[1].y, 0.2, "centered path y1");

    const raw = D.large(harmonic, curves, true, 400, 300);
    assert.equal(raw.unit, "Ω", "asRecorded large() should keep unit Ω when currentMA is known");
    approx(raw.points[0].signal, 1, 1e-9, "asRecorded first point in Ω");
    approx(raw.points[1].signal, 3, 1e-9, "asRecorded second point in Ω");
  },

  "loops() and large() stay in V when currentMA is missing"() {
    const harmonic = {
      angles: [
        {
          angle: 0,
          loops: [
            { id: "s2/1", currentMA: null, centre: 0.001, unit: "V" },
          ],
        },
      ],
    };
    const curves = {
      "s2/1": { x: [-1, 1], y: [0.001, 0.003] },
    };

    const small = D.loops(harmonic, curves, false);
    assert.ok(small.note.includes("V"), `small plot note should use V, got: ${small.note}`);

    const large = D.large(harmonic, curves, false, 400, 300);
    assert.equal(large.unit, "V", "large() should return unit V when currentMA is missing");
    assert.ok(large.svg.includes("Signal (mV)"), `large() Y-axis label should show Signal (mV), got SVG: ${large.svg}`);
    approx(large.points[0].signal, 0, 1e-9, "missing current first point in V");
    approx(large.points[1].signal, 0.002, 1e-9, "missing current second point in V");
  },

  "large() handles zero-signal curve without falling back to nano prefix"() {
    const harmonic = {
      angles: [
        {
          angle: 0,
          loops: [{ id: "s3/1", currentMA: 1.0, centre: 0, unit: "Ω" }],
        },
      ],
    };
    const curves = { "s3/1": { x: [-1, 1], y: [0, 0] } };
    const large = D.large(harmonic, curves, false, 400, 300);
    assert.equal(large.unit, "Ω");
    assert.ok(!large.svg.includes("(nΩ)"), `zero-signal curve should not use nΩ prefix, got SVG: ${large.svg}`);
  },

  "overview-large.js readout uses drawn.unit instead of hardcoded V"() {
    const src = readFileSync(new URL("../../Resources/WebLibraryTemplate/overview-large.js", import.meta.url), "utf8");
    assert.ok(!/draw\.quantity\(point\.signal,\s*"V"\)/.test(src), "overview-large.js must not hardcode \"V\" in pointer readout");
    assert.ok(/drawn\.unit/.test(src), "overview-large.js should read drawn.unit");
  },

  "conditions() shows excitation frequency when present"() {
    assert.equal(D.conditions({ temperatureK: 50, currentMA: 1.0, frequencyHz: 13.7 }), "50 K · 1 mA · 13.7 Hz");
    assert.equal(D.conditions({ temperatureK: 50, currentMA: 1.0, frequencyHz: null }), "50 K · 1 mA");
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
