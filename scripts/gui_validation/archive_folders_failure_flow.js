// Native GUI acceptance for #618: a failed save of the "Personal Archive Folders" list is reported and keeps the mapping.
// @use-helpers
//   Launch 1: the settings folder is read-only (made by replay.sh), so the Remove button cannot save. The reason is shown
//     and the row stays.
//   Between the launches (archive_folders_failure_between.sh): `archive-folders set` and `remove` fail with a reason and
//     the list is unchanged; then the permissions are restored and one command line set succeeds (the control).
//   Launch 2 (relaunch of the same fixture): the list is the last confirmed mapping plus the control; Remove now saves.
// The folder picker (NSOpenPanel) cannot be driven in the background, so a failing "set" runs through the command line,
// which shares the settings screen's save entry. run_flow.sh records the settings file (file_watch.py);
// verify_replay.py compares it with the steps reported here. Screenshots go to __SHOTS_DIR__.
const pid = __PID__;
const shots = "__SHOTS_DIR__";
const fixture = "__FIXTURE_DIR__";
const phase = "__EXPECTED_PHASE__";
if (!shots) throw new Error("Set SPINLAB_GUI_SHOTS_DIR");
if (!fixture) throw new Error("fixture path missing");
if (phase !== "launch1" && phase !== "launch2") throw new Error(`Invalid phase: "${phase}"`);

const out = { checks: {}, metrics: { steps: [] } };
const step = (name) => out.metrics.steps.push({ name, t_ms: Date.now() });

const mainWin = await SL.mainWindow(pid);
const app = await cua.getApp({ pid, windowId: mainWin.window_id });
await SL.press(app, "Library");
await SL.shows(app, "Personal Archive Folders", 15000, 1500);

const hasId = async (id) => !!(await SL.findById(app, id, { maxElements: 1500 }));
const textHas = async (s) => (await SL.tree(app, 1500)).includes(s);
const waitText = (label, s) => SL.waitFor(label, async () => (await textHas(s)) ? true : null, { timeoutMs: 12000 });
const reveal = async () => {
  try {
    await app.getState({ include_screenshot: true, max_elements: 50 });
    await app.scroll([365, 400], "down", 30);
    await cua.sleep(300);
    await app.scroll([365, 400], "up", 8);
  } catch (e) { /* scrolling is for the picture only */ }
  await cua.sleep(500);
};

if (phase === "launch1") {
  await waitText("seeded PN row", "archive/PN_folder");
  out.checks.seededPN = await hasId("ArchiveFolders.Change.PN");
  out.checks.seededPT = (await hasId("ArchiveFolders.Change.PT")) && await textHas("archive/PT_folder");
  out.checks.noFailureYet = !(await textHas("Could not save Library settings"));
  await reveal();
  await SL.shot(app, shots, "01_seeded_read_only", 1500);
  step("seeded");

  await SL.pressById(app, "ArchiveFolders.Remove.PN", { maxElements: 1500 });
  await waitText("failure reason", "Could not save Library settings");
  out.checks.reasonShown = true;
  out.checks.pnKept = (await hasId("ArchiveFolders.Change.PN")) && await textHas("archive/PN_folder");
  out.checks.ptKept = (await hasId("ArchiveFolders.Change.PT")) && await textHas("archive/PT_folder");
  await reveal();
  await SL.shot(app, shots, "02_remove_failed", 1500);
  step("remove_failed");
} else {
  await waitText("reloaded PN row", "archive/PN_folder");
  out.checks.pnKeptAfterReload = await hasId("ArchiveFolders.Change.PN");
  out.checks.ptKeptAfterReload = (await hasId("ArchiveFolders.Change.PT")) && await textHas("archive/PT_folder");
  out.checks.controlSL = (await hasId("ArchiveFolders.Change.SL")) && await textHas("archive/SL_folder");
  out.checks.noFailureShown = !(await textHas("Could not save Library settings"));
  await reveal();
  await SL.shot(app, shots, "03_reloaded_after_restore", 1500);
  step("reloaded");

  await SL.pressById(app, "ArchiveFolders.Remove.PN", { maxElements: 1500 });
  await SL.waitFor("PN row removed", async () => (await hasId("ArchiveFolders.Change.PN")) ? null : true, { timeoutMs: 12000 });
  out.checks.removedPN = !(await hasId("ArchiveFolders.Change.PN")) && await hasId("ArchiveFolders.Change.PT");
  out.checks.noFailureAfterRemove = !(await textHas("Could not save Library settings"));
  await reveal();
  await SL.shot(app, shots, "04_removed_after_restore", 1500);
  step("removed");
}

out.pass = Object.values(out.checks).every(Boolean);
return out;
