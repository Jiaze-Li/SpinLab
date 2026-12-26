// The rules of the overview page (overview-model.js) without a browser: objective grouping, default temperature,
// substrate normalization, growth extraction, ordering without scoring, and test lists.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";

const box = { window: {} };
vm.runInNewContext(readFileSync(new URL("../../Resources/WebLibraryTemplate/overview-model.js", import.meta.url), "utf8"), box);
const M = box.window.SpinLabOverview;
const plain = (value) => JSON.parse(JSON.stringify(value));

let made = 0;
const loop = (harmonic, device, facts = {}) => ({
  id: `src_${made += 1}/1`, harmonic, component: harmonic === 2 ? "y" : "x", device, temperatureK: 10, currentMA: 1, deltaR: 1, unit: "Ω",
  ratio: 50, measuredAt: "2026-01-01T00:00:00Z", file: "a.csv", review: [], ...facts,
});
const sample = (name, loops) => ({ uid: `smp_${name}`, id: name, name, batch: name.split("_")[0], loops });
const one = (loops) => M.build([sample("A_1", loops)])[0];
const angles = (b, h) => plain(b.harmonics[h]?.angles.map((a) => a.angle) ?? []);

const tests = {
  "a new temperature adds a block and a new angle adds a curve, and nothing else moves"() {
    const loops = [1, 2, 3].flatMap((h) => ["0deg", "30deg"].map((d) => loop(h, d)));
    const before = one(loops);
    assert.equal(before.blocks.length, 1);
    const warmer = one([...loops, loop(3, "30deg", { temperatureK: 45 })]);
    assert.deepEqual(plain(warmer.blocks.map((b) => b.temperatureK)), [10, 45]);
    const wider = one([...loops, loop(3, "37.5deg")]);
    assert.deepEqual(angles(wider.blocks[0], 3), [0, 30, 37.5]);
    assert.deepEqual(plain(wider.blocks[0].harmonics[1]), plain(before.blocks[0].harmonics[1]));
  },
  "different currents are never in one plot; readings of one setting are"() {
    const built = one([loop(3, "0deg", { currentMA: 0.704 }), loop(3, "30deg", { currentMA: 0.71 }), loop(3, "60deg", { currentMA: 1 })]);
    assert.deepEqual(plain(built.blocks.map((b) => [Number(b.currentMA.toFixed(2)), b.harmonics[3].angles.length])), [[0.71, 2], [1, 1]]);
  },
  "a repeated measurement shows the newest and says how many there are"() {
    const old = loop(3, "0deg", { measuredAt: "2026-01-01T00:00:00Z" }), latest = loop(3, "0deg", { measuredAt: "2026-02-01T00:00:00Z" });
    const undated = loop(3, "0deg", { measuredAt: null });
    const cell = one([undated, latest, old]).blocks[0].harmonics[3].angles[0];
    assert.equal(cell.loops[0].id, latest.id);
    assert.equal(cell.loops.length, 3);
  },
  "every loop is placed once or listed as not placed with the reason"() {
    const loops = [loop(1, "0deg"), loop(1, "0deg"), loop(null, "0deg"), loop(3, "device10"), loop(3, null), loop(3, "0deg", { temperatureK: null }), loop(3, "0deg", { currentMA: null }), loop(2, "90deg")];
    const built = one(loops);
    const placed = built.blocks.flatMap((b) => Object.values(b.harmonics).flatMap((h) => h.angles.flatMap((a) => a.loops.map((l) => l.id))));
    const waiting = built.unplaced.map((u) => u.loop.id);
    assert.deepEqual(plain([...placed, ...waiting]).sort(), loops.map((l) => l.id).sort());
    assert.deepEqual(plain(built.unplaced.map((u) => u.reasons)), [["harmonic not known"], ["no device angle"], ["no device angle"], ["temperature not known"], ["current not known"]]);
  },
  "an angle has the same colour in every sample, whatever else was measured"() {
    const slots = [0, 30, 60, 90, 120, 150, 180, 330].map(M.colorSlot);
    assert.deepEqual(plain(slots), [1, 2, 3, 4, 5, 6, 7, 8]);
    assert.equal(M.colorSlot(45), 0, "an angle without its own colour is drawn neutral with its label");
  },
  "petals need three directions; 0° and 180° are one"() {
    const petals = (...devices) => one(devices.map((d) => loop(3, d))).blocks[0].harmonics[3].hasPetals;
    assert.equal(petals("0deg", "30deg"), false);
    assert.equal(petals("0deg", "180deg", "30deg"), false);
    assert.equal(petals("0deg", "30deg", "60deg"), true);
    const missing = one([loop(3, "0deg"), loop(3, "30deg"), loop(3, "60deg", { deltaR: null })]).blocks[0].harmonics[3];
    assert.equal(missing.hasPetals, false, "a loop without ΔR has no petal");
  },
  "a petal keeps its direction, length and sign, and nothing is put between them"() {
    const petals = plain(M.petals(one([loop(3, "0deg", { deltaR: 2 }), loop(3, "30deg", { deltaR: -4 }), loop(3, "90deg", { deltaR: 1 })]).blocks[0].harmonics[3], false));
    assert.deepEqual(petals.map((p) => [p.angle, p.length, p.negative, p.inferred]), [[0, 0.5, false, false], [30, 1, true, false], [90, 0.25, false, false]]);
  },
  "the other half is inferred only when asked: 1ω and 3ω as measured, 2ω with the sign turned, never over a measured one"() {
    const inferred = (h, ...rest) => plain(M.petals(one([loop(h, "0deg"), loop(h, "30deg"), loop(h, "60deg"), ...rest]).blocks[0].harmonics[h], true)).filter((p) => p.inferred);
    assert.deepEqual(inferred(3).map((p) => [p.angle, p.negative]), [[180, false], [210, false], [240, false]]);
    assert.deepEqual(inferred(2).map((p) => p.negative), [true, true, true]);
    assert.deepEqual(inferred(3, loop(3, "180deg")).map((p) => p.angle), [210, 240]);
  },
  "blocks and harmonics expose objective spread only, with no scoring, clarity weighting, standsOut, or stray filtering"() {
    const built = one([
      loop(1, "0deg", { deltaR: 1, ratio: 0.5 }),
      loop(1, "30deg", { deltaR: 1, ratio: 0.5 }),
      loop(3, "0deg", { deltaR: 1, ratio: 2 }),
      loop(3, "30deg", { deltaR: 2, ratio: 2, stray: true }),
    ]);
    const b = built.blocks[0];
    assert.equal(b.score, undefined);
    assert.equal(b.standsOut, undefined);
    assert.equal(b.harmonics[3].weight, undefined);
    assert.equal(b.harmonics[3].stray, undefined);
    assert.equal(b.harmonics[3].largest, 2);
    assert.equal(b.harmonics[3].spread, 0.5);
  },
  "order supports only newest (undated last) and name, falling back to newest for legacy difference sort"() {
    const samples = M.build([
      { ...sample("B_2", []), newest: "2026-01-01T00:00:00Z" },
      { ...sample("C_undated", []), newest: "" },
      { ...sample("A_1", []), newest: "2026-03-01T00:00:00Z" },
      { ...sample("A_0", []), newest: "2026-03-01T00:00:00Z" },
    ]);
    assert.deepEqual(plain(M.order(samples, "newest").map((s) => s.id)), ["A_0", "A_1", "B_2", "C_undated"]);
    assert.deepEqual(plain(M.order(samples, "name").map((s) => s.id)), ["A_0", "A_1", "B_2", "C_undated"]);
    assert.deepEqual(plain(M.order(samples, "difference").map((s) => s.id)), ["A_0", "A_1", "B_2", "C_undated"]);
  },
  "defaultTemperature selects the temperature covering the most samples, breaking ties ascending"() {
    const samples = M.build([
      sample("S1", [loop(1, "0deg", { temperatureK: 30 }), loop(1, "0deg", { temperatureK: 70 }), loop(3, "0deg", { temperatureK: 70 })]),
      sample("S2", [loop(1, "0deg", { temperatureK: 50 }), loop(1, "0deg", { temperatureK: 70 })]),
      sample("S3", [loop(1, "0deg", { temperatureK: 30 }), loop(1, "0deg", { temperatureK: 50 })]),
      sample("S4", [loop(1, "0deg", { temperatureK: 70 })]),
    ]);
    assert.equal(M.defaultTemperature(samples), 70);
    // Tie between 30 K (2 samples) and 50 K (2 samples) -> 30 K
    const tied = M.build([
      sample("T1", [loop(1, "0deg", { temperatureK: 50 })]),
      sample("T2", [loop(1, "0deg", { temperatureK: 30 })]),
      sample("T3", [loop(1, "0deg", { temperatureK: 50 })]),
      sample("T4", [loop(1, "0deg", { temperatureK: 30 })]),
    ]);
    assert.equal(M.defaultTemperature(tied), 30);
    assert.equal(M.defaultTemperature([]), null);
  },
  "mainBlock picks the most complete block deterministically without scoring"() {
    const at = (t, hs, b) => hs.flatMap((h) => [loop(h, "0deg", { temperatureK: t }), loop(h, "30deg", { temperatureK: t, deltaR: h === 3 ? b : 1 })]);
    assert.equal(one([...at(10, [1, 2, 3], 1), ...at(50, [1, 2, 3], -5), ...at(90, [1, 3], -9)]).main.temperatureK, 10);
    assert.equal(one([...at(10, [3], -1), ...at(50, [1, 3], 1)]).main.temperatureK, 50);
    const built = one([...at(10, [1, 2, 3], 1), ...at(50, [1, 3], 1)]);
    assert.equal(M.blockAt(built, 50).temperatureK, 50);
    assert.equal(M.blockAt(built, 70), null);
  },
  "substrateInfo groups by orientation and defaults missing treatment to o"() {
    assert.deepEqual(plain(M.substrateInfo({ substrateDisplay: "STO(001)" })), { orientation: "STO(001)", treatment: "o", raw: "STO(001)" });
    assert.deepEqual(plain(M.substrateInfo({ substrateDisplay: "o STO(110)" })), { orientation: "STO(110)", treatment: "o", raw: "o STO(110)" });
    assert.deepEqual(plain(M.substrateInfo({ substrateDisplay: "b STO(111)" })), { orientation: "STO(111)", treatment: "b", raw: "b STO(111)" });
    assert.deepEqual(plain(M.substrateInfo({ substrateDisplay: "HF STO(111)" })), { orientation: "STO(111)", treatment: "HF", raw: "HF STO(111)" });
    assert.deepEqual(plain(M.substrateInfo({ substrateDisplay: "HF b STO(001)" })), { orientation: "STO(001)", treatment: "HF b", raw: "HF b STO(001)" });
    assert.deepEqual(plain(M.substrateInfo({ substrateDisplay: "Si" })), { orientation: "Si", treatment: "o", raw: "Si" });
    assert.deepEqual(plain(M.substrateInfo({ substrateDisplay: "" })), { orientation: "", treatment: "", raw: "" });
  },
  "extractGrowthFields reads V2 growth layers and falls back to legacy fields"() {
    const growth = {
      tags: [
        { id: "material", label: "Material", unit: null },
        { id: "growthTemperature", label: "Growth Temperature", unit: "°C" },
        { id: "oxygenPressure", label: "Oxygen Pressure", unit: "mTorr" },
        { id: "frontEnergy", label: "Front Energy", unit: "mJ" },
        { id: "growthPulseCount", label: "Growth Pulses", unit: "pulses" },
      ],
      growths: [{
        batchId: "PN10",
        order: 1,
        participants: [{ uid: "u1" }],
        parameters: [
          { tag: "material", value: "SRO", display: "SRO" },
          { tag: "growthTemperature", value: 700, display: "700 °C" },
          { tag: "oxygenPressure", value: 100, display: "100 mTorr" },
          { tag: "frontEnergy", value: 80, display: "80 mJ" },
          { tag: "growthPulseCount", value: 20000, display: "20000 pulses" },
        ],
      }],
    };
    const v2 = M.extractGrowthFields({ batchId: "PN10", sampleUID: "u1", metadata: {}, numericTags: {}, numericDisplay: {} }, growth);
    assert.equal(v2.material.display, "SRO");
    assert.equal(v2.temperature.display, "700 °C");
    assert.equal(v2.oxygen.display, "100 mT");
    assert.equal(v2.energy.display, "80 mJ");
    assert.equal(v2.pulses.display, "20k p");

    const legacy = M.extractGrowthFields({
      batchId: "LEGACY1",
      sampleUID: "u2",
      metadata: { "靶": "LSMO" },
      numericTags: { "温度": 680, "氧压": 120, "能量": 75, "厚度": 1500 },
      numericDisplay: { "温度": "680 °C", "氧压": "120 mTorr", "能量": "75 mJ", "厚度": "1500 pulses" },
    }, { growths: [] });
    assert.equal(legacy.material.display, "LSMO");
    assert.equal(legacy.temperature.display, "680 °C");
    assert.equal(legacy.oxygen.display, "120 mT");
    assert.equal(legacy.energy.display, "75 mJ");
    assert.equal(legacy.pulses.display, "1.5k p");
  },
  "the tests of a sample have one fixed order and a name; the plots shown first are one of each file"() {
    assert.deepEqual(plain(M.testsOf({ tests: { RT: 2, unknown: 1, AHE: 3 } })).map((t) => [t.key, t.name, t.files]), [["AHE", "AHE", 3], ["RT", "R–T", 2], ["unknown", "Not known", 1]]);
    const plot = (id, test, signal) => ({ id, test, signal });
    const plots = [plot("a/0", "RT", "1st Y"), plot("a/1", "RT", "1st X"), plot("b/0", "RT", "Bridge 1"), plot("c/0", "AFM", "AmplitudeRetrace"), plot("c/1", "AFM", "HeightRetrace"), plot("d/0", null, "R")];
    assert.deepEqual(plain(M.onePerFile(plots, "RT")).map((p) => p.id), ["a/1", "b/0"]);
    assert.deepEqual(plain(M.onePerFile(plots, "AFM")).map((p) => p.id), ["c/1"]);
    assert.deepEqual(plain(M.onePerFile(plots, "unknown")).map((p) => p.id), ["d/0"]);
  },
};

let failed = 0;
for (const [name, test] of Object.entries(tests)) {
  try { test(); console.log(`ok   ${name}`); } catch (error) { failed += 1; console.log(`FAIL ${name}\n     ${String(error.message).split("\n").slice(0, 6).join("\n     ")}`); }
}
process.exit(failed ? 1 : 0);
