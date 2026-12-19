// Native GUI acceptance for #655: the Inbox page discards empty measurements and stray logs.
// @use-helpers
// The fixture's start-up drop (seed_inbox_drop.txt) plans a synthetic folder through the Inbox's folder-drop entry:
// an empty PPMS run (0-byte full + slim CSV and its log) holding a valid run, a stray log, and a valid run with its log.
//   Step 1: the empty run's files and the stray log are listed as discarded with their reasons; the valid runs are
//           pending in the Inbox, and the valid run's log is not discarded.
//   Step 2: confirm moving them to the Trash; the summary reports it and the list is gone.
//           The guest Trash, the untouched valid files and the empty archive are recorded after the run
//           (replay.sh `post_confirm.json`, checked by verify_replay.py).
// Screenshots go to __SHOTS_DIR__.
const pid = __PID__;
const shots = "__SHOTS_DIR__";
const phase = "__EXPECTED_PHASE__";
if (!shots) throw new Error("Set SPINLAB_GUI_SHOTS_DIR");
if (phase !== "launch1") throw new Error(`Invalid phase: "${phase}"`);

const out = { checks: {}, metrics: { steps: [] } };
const step = (name) => out.metrics.steps.push({ name, t_ms: Date.now() });

const mainWin = await SL.mainWindow(pid);
const app = await cua.getApp({ pid, windowId: mainWin.window_id });
const MAX = 1500;
await SL.shows(app, "Discarded (not kept)", 30000, MAX);
const text = async () => await SL.tree(app, MAX);
const t1 = await text();
out.checks.emptyCsv = t1.includes("PN999_SRO110_0deg_123w.csv");
out.checks.emptySlim = t1.includes("PN999_SRO110_0deg_123w_full.csv");
out.checks.emptyRunLog = t1.includes("run.log");
out.checks.strayLog = t1.includes("lonely") && t1.includes("stray.log");
out.checks.emptyReason = t1.includes("Empty measurement (no data)");
out.checks.strayReason = t1.includes("Stray log (no measurement in its folder)");
out.checks.validLogKept = !t1.includes("good.log");
out.checks.validRunsPending = t1.includes("PN999_SRO110_60deg_123w") && t1.includes("PN999_SRO110_90deg_123w");
out.metrics.fileLines = t1.split("\n").filter(l => /\.(csv|log)/.test(l)).map(l => l.trim().slice(0, 160));
await SL.shot(app, shots, "01_discards_planned", MAX);
step("planned");

// AXPress can fail with -25205 on SwiftUI buttons (the first run did at the confirm step): wait until the button exists,
// press it, and fall back to a pixel click at its centre. The confirmation dialog may be a sheet window of its own.
const clickEl = async (view, el) => {
  try { await view.click(el.element_token); return "ax"; } catch (e) {
    const st = await view.getState({ include_screenshot: false, max_elements: 50 });
    const wb = st.window_bounds;
    const f = (await view.query({ role: "button", name: el.label })).find(b => b.label === el.label)?.frame || el.frame;
    await view.click([Math.round(f.x + f.w / 2 - wb.x), Math.round(f.y + f.h / 2 - wb.y)]);
    return "pixel";
  }
};
const findBtn = async (view, test) => {
  const bs = (await view.query({ role: "button" })) || [];
  return bs.find(b => b.label && test(b.label) && b.enabled !== false) || null;
};
const trashBtn = await SL.waitFor("Move N File(s) to Trash button", () => findBtn(app, l => /^Move \d+ File\(s\) to Trash$/.test(l)), { timeoutMs: 15000 });
out.metrics.trashButtonClick = await clickEl(app, trashBtn);
const confirm = await SL.waitFor("confirmation 'Move to Trash' button", async () => {
  const wins = await SL.windows(pid);
  for (const w of wins.filter(w => w.window_id !== mainWin.window_id)) {
    const v = await cua.getApp({ pid, windowId: w.window_id });
    const b = await findBtn(v, l => l === "Move to Trash");
    if (b) return { view: v, b };
  }
  const b = await findBtn(app, l => l === "Move to Trash");
  return b ? { view: app, b } : null;
}, { timeoutMs: 15000 });
await cua.sleep(500);
out.metrics.confirmClick = await clickEl(confirm.view, confirm.b);
// The confirmation dialog may be a window of its own that closes after the click (the main window id can change
// with it): look the main window up again and read the page from there.
const mainAfter = await SL.waitFor("main window after confirm", async () => (await SL.windows(pid)).find(w => w.title === "SpinLabGUITest"), { timeoutMs: 15000 });
const appAfter = await cua.getApp({ pid, windowId: mainAfter.window_id });
await SL.shows(appAfter, "discarded file(s) moved to the Trash", 20000, MAX);
const t2 = await SL.tree(appAfter, MAX);
out.checks.summary = t2.includes("4 discarded file(s) moved to the Trash");
out.checks.listGone = !t2.includes("stray.log") && !t2.includes("Empty measurement (no data)");
out.checks.validRunsStillPending = t2.includes("PN999_SRO110_60deg_123w");
await SL.shot(appAfter, shots, "02_after_confirm", MAX);
step("confirmed");

out.pass = Object.values(out.checks).every(Boolean);
return out;
