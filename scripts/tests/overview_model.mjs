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
  "angles that are all 60° apart cannot show a 60° repeat, and it says so"() {
    const note = (...devices) => one(devices.map((d) => loop(3, d))).blocks[0].harmonics[3].onlySixty;
    assert.equal(note("0deg", "60deg"), true);
    assert.equal(note("0deg", "60deg", "120deg"), true);
    assert.equal(note("0deg", "30deg", "60deg"), false);
    assert.equal(note("0deg", "180deg"), false, "one direction is no comparison");
  },
  "1ω alike and 3ω different comes first; no 1ω stays in the list; weak loops do not jump ahead; currents are not compared"() {
    const pair = (h, a, b, facts) => [loop(h, "0deg", { deltaR: a, ...facts }), loop(h, "30deg", { deltaR: b, ...facts })];
    const samples = M.build([
      sample("A_flat", [...pair(1, 1, 1), ...pair(3, 1, 1)]),
      sample("B_special", [...pair(1, 1, 1.01), ...pair(3, 1, -1)]),
      sample("C_both", [...pair(1, 1, 0.1), ...pair(3, 1, -1)]),
      sample("D_no_control", pair(3, 1, -1)),
      sample("E_noise", [...pair(1, 1, 1), ...pair(3, 1, -1, { ratio: 0.5 })]),
      sample("F_currents", [loop(3, "0deg", { deltaR: 1 }), loop(3, "30deg", { deltaR: -1, currentMA: 2 })]),
    ]);
    const order = plain(M.order(samples, "difference").map((s) => s.id));
    assert.equal(order[0], "B_special");
    assert.equal(order.length, 6);
    assert.equal(order[1], "D_no_control");
    assert.ok(order.indexOf("E_noise") > order.indexOf("D_no_control"));
    const by = Object.fromEntries(samples.map((s) => [s.id, s]));
    assert.equal(by.D_no_control.main.noControl, true);
    assert.equal(by.F_currents.main.score, 0);
    assert.equal(by.B_special.main.standsOut, true);
    assert.equal(by.E_noise.main.standsOut, false);
    assert.deepEqual(plain(M.order(samples, "name").map((s) => s.id))[0], "A_flat");
  },
  "a large value that is mostly scatter does not borrow the clearness of a small clear one"() {
    const noisy = one([loop(3, "0deg", { deltaR: 0.1, ratio: 200 }), loop(3, "30deg", { deltaR: 1, ratio: 2 })]);
    assert.equal(noisy.blocks[0].harmonics[3].weight, 0.2);
  },
  "the shown temperature has all three harmonics and the largest difference, or else the most complete one"() {
    const at = (t, hs, b) => hs.flatMap((h) => [loop(h, "0deg", { temperatureK: t }), loop(h, "30deg", { temperatureK: t, deltaR: h === 3 ? b : 1 })]);
    assert.equal(one([...at(10, [1, 2, 3], 0.9), ...at(50, [1, 2, 3], -1), ...at(90, [1, 3], -2)]).main.temperatureK, 50);
    assert.equal(one([...at(10, [3], -1), ...at(50, [1, 3], 1)]).main.temperatureK, 50);
    const built = one([...at(10, [1, 2, 3], 1), ...at(50, [1, 3], 1)]);
    assert.equal(M.blockAt(built, 50).temperatureK, 50);
    assert.equal(M.blockAt(built, 70), null, "a temperature the sample does not have is said, not replaced");
  },
  "3ω that differs between opposite directions is pointed out"() {
    assert.equal(one([loop(3, "0deg", { deltaR: 1 }), loop(3, "180deg", { deltaR: 0.5 })]).blocks[0].harmonics[3].oppositeDiffers, true);
    assert.equal(one([loop(3, "0deg", { deltaR: 1 }), loop(3, "180deg", { deltaR: 0.97 })]).blocks[0].harmonics[3].oppositeDiffers, false);
  },
  "a loop with a stray reading is shown, but neither stretches the petals nor moves the sample up"() {
    const clean = [1, 3].flatMap((h) => ["0deg", "30deg", "60deg"].map((d) => loop(h, d)));
    const built = one([...clean, loop(3, "90deg", { deltaR: 50, stray: true })]);
    const third = built.blocks[0].harmonics[3];
    assert.deepEqual(angles(built.blocks[0], 3), [0, 30, 60, 90]);
    assert.equal(third.largest, 1);
    assert.equal(built.main.score, 0);
    assert.deepEqual(plain(M.petals(third, true)).map((p) => p.angle), [0, 30, 60, 180, 210, 240]);
    assert.deepEqual(plain(third.stray), [90]);
    assert.equal(one([loop(3, "0deg", { stray: true })]).blocks[0].harmonics[3].hasPetals, false);
  },
  "samples without field sweeps are in the list, after those that can be compared; the newest data can come first"() {
    const samples = M.build([{ ...sample("A_heat", []), newest: "2026-03-01T00:00:00Z" }, { ...sample("B_loops", [loop(3, "0deg")]), newest: "2026-01-01T00:00:00Z" }, { ...sample("C_none", []), newest: "" }]);
    assert.equal(samples[0].main, null);
    assert.deepEqual(plain(M.order(samples, "difference").map((s) => s.id)), ["B_loops", "A_heat", "C_none"]);
    assert.deepEqual(plain(M.order(samples, "newest").map((s) => s.id)), ["A_heat", "B_loops", "C_none"]);
  },
  "the tests of a sample have one fixed order and a name; the plots shown first are one of each file"() {
    assert.deepEqual(plain(M.testsOf({ tests: { RT: 2, unknown: 1, AHE: 3 } })).map((t) => [t.key, t.name, t.files]), [["AHE", "AHE", 3], ["RT", "RT", 2], ["unknown", "Not known", 1]]);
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
