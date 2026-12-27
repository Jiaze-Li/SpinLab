// The rules of the overview page (overview-model.js) without a browser: where a loop goes, what is compared, what is first.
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
const block = (built, t, i = 1) => built.blocks.find((b) => b.temperatureK === t && Math.abs(b.currentMA - i) < 0.01);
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
  "different currents and frequencies are never fuzzily merged in JS; Swift conditionGroupID groups them"() {
    // Without Swift conditionGroupID, JS uses exact (T, I, f) only (no 3% fuzzy current clustering).
    const ungrouped = one([
      loop(3, "0deg", { currentMA: 1.000, frequencyHz: 13.7 }),
      loop(3, "30deg", { currentMA: 1.025, frequencyHz: 13.7 }),
      loop(3, "60deg", { currentMA: 1.000, frequencyHz: 137.0 }),
    ]);
    assert.equal(ungrouped.blocks.length, 3);
    // With Swift conditionGroupID and spread, JS strictly honors Swift's group metadata and spread.
    const grouped = M.build([{
      uid: "smp_S", id: "S", name: "S", batch: "S",
      conditionGroups: [{ groupID: "g_0", excitationGroupID: "ex_0", temperatureK: 10.0, currentMA: 1.0075, frequencyHz: 13.7, harmonics: { "3": { harmonic: 3, unit: "Ω", spread: 0.42 } } }],
      loops: [
        loop(3, "0deg", { currentMA: 1.000, frequencyHz: 13.7, conditionGroupID: "g_0", excitationGroupID: "ex_0" }),
        loop(3, "30deg", { currentMA: 1.015, frequencyHz: 13.7, conditionGroupID: "g_0", excitationGroupID: "ex_0" }),
      ],
    }])[0];
    assert.equal(grouped.blocks.length, 1);
    assert.equal(grouped.blocks[0].groupID, "g_0");
    assert.equal(grouped.blocks[0].frequencyHz, 13.7);
    assert.equal(grouped.blocks[0].harmonics[3].spread, 0.42);
  },
  "a repeated measurement shows the newest and says how many there are"() {
    const old = loop(3, "0deg", { measuredAt: "2026-01-01T00:00:00Z" }), latest = loop(3, "0deg", { measuredAt: "2026-02-01T00:00:00Z" });
    const undated = loop(3, "0deg", { measuredAt: null });
    const cell = one([undated, latest, old]).blocks[0].harmonics[3].angles[0];
    assert.equal(cell.loops[0].id, latest.id);
    assert.equal(cell.loops.length, 3);
  },
  "same measuredAt tie-breaking uses Swift lexicographical string sort, not numeric collation"() {
    const s10 = loop(3, "0deg", { id: "src_10/1", measuredAt: "2026-01-01T00:00:00Z" });
    const s2 = loop(3, "0deg", { id: "src_2/1", measuredAt: "2026-01-01T00:00:00Z" });
    const cell = one([s10, s2]).blocks[0].harmonics[3].angles[0];
    assert.equal(cell.loops[0].id, "src_2/1");
    assert.equal(cell.loops[1].id, "src_10/1");
  },
  "same 50 K and 1 mA at 13.7 Hz (g_0) and 137 Hz (g_1) stay distinct with separate spread and excitationGroupID"() {
    const built = M.build([{
      uid: "smp_freq", id: "F1", name: "F1", batch: "F1",
      conditionGroups: [
        { groupID: "g_0", excitationGroupID: "ex_0", temperatureK: 50, currentMA: 1, frequencyHz: 13.7, harmonics: { "1": { harmonic: 1, unit: "Ω", spread: 0.11 } } },
        { groupID: "g_1", excitationGroupID: "ex_1", temperatureK: 50, currentMA: 1, frequencyHz: 137, harmonics: { "1": { harmonic: 1, unit: "Ω", spread: 0.77 } } },
      ],
      loops: [
        loop(1, "0deg", { id: "f13_0/1", temperatureK: 50, currentMA: 1, frequencyHz: 13.7, conditionGroupID: "g_0", excitationGroupID: "ex_0", deltaR: 1.0 }),
        loop(1, "0deg", { id: "f137_0/1", temperatureK: 50, currentMA: 1, frequencyHz: 137, conditionGroupID: "g_1", excitationGroupID: "ex_1", deltaR: 3.5 }),
      ],
    }])[0];
    assert.equal(built.blocks.length, 2);
    assert.equal(built.blocks[0].groupID, "g_0");
    assert.equal(built.blocks[0].excitationGroupID, "ex_0");
    assert.equal(built.blocks[0].frequencyHz, 13.7);
    assert.equal(built.blocks[0].harmonics[1].spread, 0.11);
    assert.equal(built.blocks[1].groupID, "g_1");
    assert.equal(built.blocks[1].excitationGroupID, "ex_1");
    assert.equal(built.blocks[1].frequencyHz, 137);
    assert.equal(built.blocks[1].harmonics[1].spread, 0.77);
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
  "spread is taken strictly from Swift conditionGroups, never computed in JS"() {
    assert.equal(one([loop(3, "0deg", { deltaR: 1 }), loop(3, "180deg", { deltaR: 0.5 })]).blocks[0].harmonics[3].spread, null);
    assert.equal(one([loop(3, "0deg", { deltaR: 1 }), loop(3, "180deg", { deltaR: 0.5 })]).blocks[0].harmonics[3].oppositeDiffers, undefined);
    assert.equal(one([loop(3, "0deg"), loop(3, "60deg")]).blocks[0].harmonics[3].onlySixty, undefined);
  },
  "order sorts by newest (undated last) or by sample name; defaultTemperature picks widest coverage"() {
    const at = (t, hs, b) => hs.flatMap((h) => [loop(h, "0deg", { temperatureK: t }), loop(h, "30deg", { temperatureK: t, deltaR: h === 3 ? b : 1 })]);
    const s1 = { ...one([...at(10, [1, 2, 3], 0.9), ...at(50, [1, 2, 3], -1)]), newest: "2026-03-01T00:00:00Z", id: "B_new", name: "B_new" };
    const s2 = { ...one([...at(10, [1, 3], 1)]), newest: "2026-01-01T00:00:00Z", id: "A_old", name: "A_old" };
    const s3 = { ...one([]), newest: "", id: "C_undated", name: "C_undated" };
    assert.equal(M.defaultTemperature([s1, s2, s3]), 10);
    assert.deepEqual(plain(M.order([s3, s2, s1], "newest").map((s) => s.id)), ["B_new", "A_old", "C_undated"]);
    assert.deepEqual(plain(M.order([s3, s2, s1], "name").map((s) => s.id)), ["A_old", "B_new", "C_undated"]);
  },
  "the shown temperature is the most complete block, then most angles, then lowest T"() {
    const at = (t, hs, b) => hs.flatMap((h) => [loop(h, "0deg", { temperatureK: t }), loop(h, "30deg", { temperatureK: t, deltaR: h === 3 ? b : 1 })]);
    assert.equal(one([...at(10, [1, 2, 3], 0.9), ...at(50, [1, 2, 3], -1), ...at(90, [1, 3], -2)]).main.temperatureK, 10);
    assert.equal(one([...at(10, [3], -1), ...at(50, [1, 3], 1)]).main.temperatureK, 50);
    const built = one([...at(10, [1, 2, 3], 1), ...at(50, [1, 3], 1)]);
    assert.equal(M.blockAt(built, 50).temperatureK, 50);
    assert.equal(M.blockAt(built, 70), null, "a temperature the sample does not have is said, not replaced");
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
