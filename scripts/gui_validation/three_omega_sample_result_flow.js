// @use-helpers
// Acceptance for #819: a saved 3ω result says how it came about.
// Fixture (replay.sh): the V2 Library exported by `resultWithoutChoosingRT` — PN501 with five 3ω sweeps, the RT curve and
// the dimensions of device 30deg, and two empty Result Definitions, alpha and beta. verify_replay.py checks what was stored.
//   1. Workbench: Search, Analyze, Scaling Law, then write α and β to the Sample Result.
//   2. Library: both values show "HFE, 3ω X, algorithm N".
//   3. A number typed over α shows "Entered by hand"; β keeps its line.
const PID = __PID__;
const SHOTS_DIR = "__SHOTS_DIR__";
if (!SHOTS_DIR) throw new Error("Set SPINLAB_GUI_SHOTS_DIR");
const MAX = 1100;
const TYPED = "0.25"; // TYPED_RESULT in verify_replay.py
const COMPUTED = /HFE, 3ω X, algorithm \d+/;

const out = { checks: {}, shots: [], values: {} };
const win = await SL.mainWindow(PID);
const main = await cua.getApp({ pid: PID, windowId: win.window_id });
const lines = async (view) => (await SL.tree(view, MAX)).split("\n");

// The window (sheet or dialog first, else the main one) that shows a text.
const viewShowing = (text) => SL.waitFor(`window with "${text}"`, async () => {
  const all = await SL.windows(PID);
  const isMain = (w) => w.window_id === win.window_id;
  for (const w of [...all.filter(w => !isMain(w)), ...all.filter(isMain)]) {
    const view = await cua.getApp({ pid: PID, windowId: w.window_id });
    if ((await SL.tree(view, MAX)).includes(text)) return view;
  }
  return null;
});

// A text field takes keys only after a pixel click, so its frame is read right before it, scrolled into view if needed.
const clickPoint = async (screenX, screenY) => {
  const state = await main.getState({ include_screenshot: true, max_elements: 50 });
  const b = state.window_bounds;
  const scale = (state.screenshot_width || b.width) / b.width;
  await main.click([Math.round((screenX - b.x) * scale), Math.round((screenY - b.y) * scale)]);
};
// `is` picks the field by what the query says about it: its id or its placeholder.
const typeInto = async (label, is, text) => {
  const find = async () => ((await main.query({ role: "textfield" })) || []).find(f => is(JSON.stringify(f))) || null;
  for (let i = 0; i < 12; i++) {
    const field = await SL.waitFor(`field ${label}`, find);
    const state = await main.getState({ include_screenshot: true, max_elements: 50 });
    const b = state.window_bounds;
    const scale = (state.screenshot_width || b.width) / b.width;
    const x = field.frame.x + field.frame.w / 2 - b.x;
    const y = field.frame.y + field.frame.h / 2 - b.y;
    if (y > b.height - 30 || y < 60) {
      await main.scroll([Math.round(x * scale), Math.round(b.height / 2 * scale)], y < 60 ? "up" : "down", 3);
      await cua.sleep(500);
      continue;
    }
    await main.click([Math.round(x * scale), Math.round(y * scale)]);
    await cua.sleep(250);
    await main.typeText(text);
    return;
  }
  throw new Error(`field ${label} never came into view`);
};

try {
// 1. Workbench -> 3w -> Search -> Select All -> Analyze -> Scaling Law. The RT of the same device is used by itself.
if (!(await SL.button(main, "3w"))) await SL.press(main, "Workbench");
await SL.press(main, "3w");
await typeInto("search", f => f.includes("workbench.searchField") || f.includes("e.g. PN20"), "3w PN501"); // an empty query is refused
await SL.pressById(main, "workbench.searchButton");
// "Select All" is inside a menu. The "All devices" row does the same; it is no button, but lies midway between two.
const rowButton = (label) => SL.waitFor(`result row "${label}"`, async () =>
  ((await main.query({ role: "button", name: label })) || []).find(b => b.label.startsWith(label)));
const above = (await rowButton("PN501 STO(001)")).frame;
const below = (await rowButton("30deg")).frame;
await clickPoint(below.x + below.w / 2, (above.y + above.h / 2 + below.y + below.h / 2) / 2);
await SL.pressById(main, "workbench.analyzeButton");
await SL.shows(main, "Analyzed 5 field-sweep file(s)", 30000, MAX);
await main.setValue({ role: "popupbutton", name: "Tab" }, "Scaling Law");
// Buttons are found by what they say: a control group's own id hides the ids of the buttons in it.
const buttonNamed = async (view, label) =>
  ((await view.query({ role: "button", name: label })) || []).filter(b => b.label === label && b.enabled !== false);
for (const [i, name] of ["alpha", "beta"].entries()) {
  const open = await SL.waitFor(`${name} write button`, async () => {
    const both = await buttonNamed(main, "Write to Sample Result…");
    return both.length === 2 && both.sort((p, q) => p.frame.y - q.frame.y)[i]; // α above β
  }, { timeoutMs: 30000 });
  await main.click(open.element_token);
  const sheet = await viewShowing("Will write");
  // The Definition for this device is preselected and the units match, so Write is enabled at once.
  const ready = () => SL.waitFor(`${name} ready to write`, async () => (await buttonNamed(sheet, "Write"))[0]);
  await ready();
  if (name === "alpha") out.shots.push(await SL.shot(sheet, SHOTS_DIR, "01_alpha_sheet"));
  const write = await ready(); // a screenshot makes the earlier button token stale
  await sheet.click(write.element_token);
  await SL.shows(main, `written to ${name}`, 12000, MAX);
}
out.checks.bothWritten = true;

// 2. Library -> PN501: the method line under each value
await SL.waitFor("PN sidebar row", async () => {
  if (await SL.button(main, "PN")) return true;
  await SL.press(main, "Library");
  await cua.sleep(1200);
  return false;
});
const batchRow = async () =>
  ((await main.query({ role: "button", name: "PN501" })) || []).find(b => b.label.startsWith("PN501"));
if (!(await batchRow())) await SL.press(main, "PN");
await main.click((await SL.waitFor("PN501 row", batchRow)).element_token);

// The rows come in the order of the Definitions; each ends in its "New value" field.
const isInput = (text) => text.includes("New value") || /library\.sampleResults\.rdef_[0-9a-f]+\.input/.test(text);
const methodLine = async (name) => {
  const all = await lines(main);
  const ends = all.flatMap((line, i) => (line.includes("AXTextField") && isInput(line) ? [i] : []));
  const at = ["alpha", "beta"].indexOf(name);
  const text = ends.length === 2 ? all.slice(at ? ends[at - 1] + 1 : Math.max(0, ends[0] - 8), ends[at]).join("\n") : "";
  return text.includes(name) ? text : "";
};
for (const name of ["alpha", "beta"]) {
  out.values[name] = await SL.waitFor(`method of ${name}`, async () => ((await methodLine(name)).match(COMPUTED) || [])[0]);
}
out.checks.computedMethodShown = true;
out.checks.smallValueNotZero = /\d\.\d+e-\d+/.test(await methodLine("alpha")); // α is about 6e-8 here
out.shots.push(await SL.shot(main, SHOTS_DIR, "02_results_computed"));

// 3. Type a number over α
await typeInto("alpha value", isInput, TYPED); // the first such field is α's
const confirm = await SL.waitFor("alpha Confirm", async () => (await buttonNamed(main, "Confirm"))[0]); // enabled only where a draft is typed
await main.click(confirm.element_token);
const dialog = await viewShowing("The previous value is not kept.");
out.shots.push(await SL.shot(dialog, SHOTS_DIR, "03_replace_dialog"));
await SL.press(dialog, "Replace Value");
await SL.waitFor("alpha entered by hand", async () => (await methodLine("alpha")).includes("Entered by hand"));
out.checks.handEntryShown = true;
out.checks.betaUnchanged = COMPUTED.test(await methodLine("beta"));
out.shots.push(await SL.shot(main, SHOTS_DIR, "04_results_hand_entered"));
} catch (e) {
  // what the window showed when it stopped, for the evidence
  const shown = await SL.tree(main, MAX);
  for (let i = 0; i < Math.min(shown.length, 40000); i += 1500) console.log(shown.slice(i, i + 1500)); // one entry holds about 2000 characters
  await SL.shot(main, SHOTS_DIR, "99_stopped_here");
  throw e;
}

out.pass = Object.values(out.checks).every(Boolean);
return out;
