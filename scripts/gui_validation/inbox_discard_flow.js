// Native GUI acceptance for #655: the Inbox page discards empty measurements and stray logs.
// @use-helpers
// The fixture's start-up drop (seed_inbox_drop.txt) plans a synthetic folder through the Inbox's folder-drop entry:
// an empty PPMS run (0-byte full + slim CSV and its log) holding a valid run, a stray log, and a valid run with its log.
//   Step 1: the empty run's files and the stray log are listed as discarded with their reasons; the valid runs are
//           pending in the Inbox, and the valid run's log is not discarded.
//   Step 2: confirm moving them to the Trash; the summary reports it and the list is gone.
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

await SL.pressById(app, "Inbox.Discarded.Trash", { maxElements: MAX });
await SL.press(app, "Move to Trash");
await SL.shows(app, "discarded file(s) moved to the Trash", 20000, MAX);
const t2 = await text();
out.checks.summary = t2.includes("4 discarded file(s) moved to the Trash");
out.checks.listGone = !t2.includes("stray.log") && !t2.includes("Empty measurement (no data)");
out.checks.validRunsStillPending = t2.includes("PN999_SRO110_60deg_123w");
await SL.shot(app, shots, "02_after_confirm", MAX);
step("confirmed");

out.pass = Object.values(out.checks).every(Boolean);
return out;
