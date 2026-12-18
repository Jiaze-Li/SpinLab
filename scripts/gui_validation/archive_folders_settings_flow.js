// Native GUI acceptance for #599: the "Personal Archive Folders" list in Library settings.
// @use-helpers
//   Launch 1: the two mappings written through the command line are listed; remove one with its Remove button.
//   Between the launches (archive_folders_between.sh): `archive-folders set` changes one and adds one.
//   Launch 2 (relaunch of the same fixture): the list shows the removal saved by launch 1 and both command line edits.
// The folder picker (NSOpenPanel) could not be driven in the background: Cmd+Shift+G never opened its go-to sheet,
// so change and add go through the command line, which shares the settings screen's save entry.
// run_flow.sh records the settings file after every change (file_watch.py); verify_replay.py compares it with the
// steps reported here. Screenshots go to __SHOTS_DIR__.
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
  // the group sits below the Library root and backup groups: go to the bottom of the list, then back up to it
  try {
    await app.getState({ include_screenshot: true, max_elements: 50 }); // pixel scrolling needs a screenshot read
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
  out.checks.noSLYet = !(await hasId("ArchiveFolders.Change.SL"));
  await reveal();
  await SL.shot(app, shots, "01_seeded_by_cli", 1500);
  step("seeded");

  await SL.pressById(app, "ArchiveFolders.Remove.PN", { maxElements: 1500 });
  await SL.waitFor("PN row removed", async () => (await hasId("ArchiveFolders.Change.PN")) ? null : true, { timeoutMs: 12000 });
  out.checks.removedPN = !(await hasId("ArchiveFolders.Change.PN")) && await hasId("ArchiveFolders.Change.PT");
  await reveal();
  await SL.shot(app, shots, "02_removed", 1500);
  step("removed");
} else {
  await waitText("changed PT row", "archive/PT_changed");
  out.checks.changedPT = (await hasId("ArchiveFolders.Change.PT")) && !(await textHas("archive/PT_folder"));
  out.checks.addedSL = (await hasId("ArchiveFolders.Change.SL")) && await textHas("archive/SL_folder");
  out.checks.noPN = !(await hasId("ArchiveFolders.Change.PN"));
  await reveal();
  await SL.shot(app, shots, "03_after_cli_change_and_add", 1500);
  step("relaunched");
}

out.pass = Object.values(out.checks).every(Boolean);
return out;
