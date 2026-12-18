// Native GUI acceptance for #599: the "Personal Archive Folders" list in Library settings.
// @use-helpers
//   Launch 1: the two mappings written through the command line are listed; change one through the folder picker
//             (Cmd+Shift+G, typed path), remove one, add one through the picker.
//   Launch 2 (relaunch of the same fixture): the list is the one saved by launch 1.
// run_flow.sh records the settings file after every change (file_watch.py); verify_replay.py compares it with the
// steps reported here. Screenshots go to __SHOTS_DIR__.
const pid = __PID__;
const shots = "__SHOTS_DIR__";
const fixture = "__FIXTURE_DIR__";
const phase = "__EXPECTED_PHASE__";
if (!shots) throw new Error("Set SPINLAB_GUI_SHOTS_DIR");
if (!fixture) throw new Error("fixture path missing");
if (phase !== "launch1" && phase !== "launch2") throw new Error(`Invalid phase: "${phase}"`);
const archive = `${fixture}/config/archive`;

const out = { checks: {}, metrics: { steps: [] } };
const step = (name) => out.metrics.steps.push({ name, t_ms: Date.now() });

const mainWin = await SL.mainWindow(pid);
const app = await cua.getApp({ pid, windowId: mainWin.window_id });
await SL.press(app, "Library");
await SL.shows(app, "Personal Archive Folders", 15000, 1500);

const hasId = async (id) => !!(await SL.findById(app, id, { maxElements: 1500 }));
const rowText = async () => await SL.tree(app, 1500);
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

// Drives the open panel: Cmd+Shift+G, the typed folder, Return to go there, then Choose.
const pickFolder = async (triggerId, path) => {
  const before = (await SL.windows(pid)).map(w => w.window_id);
  try {
    await SL.pressById(app, triggerId, { maxElements: 1500 });
  } catch (e) {
    // the button's action opens the picker with runModal and only returns once it closes; whether it worked
    // is decided by the picker window appearing
  }
  const win = await SL.waitFor("folder picker window", async () => (await SL.windows(pid)).find(w => !before.includes(w.window_id)), { timeoutMs: 15000 });
  const panel = await cua.getApp({ pid, windowId: win.window_id });
  // the go-to-folder sheet opens on Cmd+Shift+G (or "/") once the file browser has the keyboard focus
  const findGoTo = async () => {
    const st = await SL.treeState(panel, 400);
    const line = (st.tree_markdown || "").split("\n").find(l => /AX(TextField|ComboBox)/.test(l) && !/id=Search/.test(l));
    const m = line && line.match(/^\s*-\s*\[(\d+)\]/);
    return m ? { element_token: `${st.snapshot_id}:${m[1]}`, line } : null;
  };
  let input = null;
  // give the file browser the keyboard focus by clicking its empty area, then open the sheet
  await panel.getState({ include_screenshot: true, max_elements: 50 });
  await panel.click([450, 330]);
  await cua.sleep(600);
  for (const key of [["cmd", "shift", "g"], ["/"]]) {
    try { await panel.hotkey(key); } catch (e) { out.metrics.hotkeyError = String(e.message).slice(0, 200); }
    input = await SL.waitFor("go-to-folder field", findGoTo, { timeoutMs: 4000 }).catch(() => null);
    if (input) { out.metrics.goToKey = key.join("+"); break; }
  }
  if (!input) {
    await SL.shot(panel, shots, `diag_picker_nosheet_${triggerId.replace(/\W/g, "_")}`, 300);
    throw new Error(`go-to-folder sheet did not open; picker tree tail: ${(await SL.tree(panel, 400)).slice(-1500)}`);
  }
  console.log("go-to field: " + input.line);
  try {
    await panel.typeText(path, input.element_token);
    out.metrics.pickerInput = "typeText";
  } catch (e) {
    const fresh = await SL.treeState(panel, 400);
    const ln = input.line.match(/^\s*-\s*\[(\d+)\]/)[1];
    await panel.setValue(`${fresh.snapshot_id}:${ln}`, path);
    out.metrics.pickerInput = "setValue";
  }
  await cua.sleep(500);
  await panel.pressKey("return");
  await cua.sleep(1200);
  const choose = await SL.waitFor('picker button "Open" or "Choose"', async () => (await SL.button(panel, "Choose")) || (await SL.button(panel, "Open")), { timeoutMs: 10000 });
  await panel.click(choose.element_token);
  await SL.waitFor("folder picker closed", async () => !(await SL.windows(pid)).some(w => w.window_id === win.window_id), { timeoutMs: 10000 });
  await cua.sleep(500);
};

const textHas = async (s) => (await rowText()).includes(s);
const waitText = (label, s) => SL.waitFor(label, async () => (await textHas(s)) ? true : null, { timeoutMs: 12000 });
const waitGone = (label, id) => SL.waitFor(label, async () => (await hasId(id)) ? null : true, { timeoutMs: 12000 });

if (phase === "launch1") {
  await waitText("seeded PN row", "archive/PN_folder");
  out.checks.seededPN = await hasId("ArchiveFolders.Change.PN");
  out.checks.seededPT = (await hasId("ArchiveFolders.Change.PT")) && await textHas("archive/PT_folder");
  out.checks.noSLYet = !(await hasId("ArchiveFolders.Change.SL"));
  await reveal();
  await SL.shot(app, shots, "01_seeded_by_cli", 1500);
  step("seeded");

  await pickFolder("ArchiveFolders.Change.PT", `${archive}/PT_changed`);
  await waitText("changed PT row", "archive/PT_changed");
  out.checks.changedPT = await textHas("archive/PT_changed");
  await reveal();
  await SL.shot(app, shots, "02_changed", 1500);
  step("changed");

  await SL.pressById(app, "ArchiveFolders.Remove.PN", { maxElements: 1500 });
  await waitGone("PN row removed", "ArchiveFolders.Change.PN");
  out.checks.removedPN = !(await hasId("ArchiveFolders.Change.PN"));
  await reveal();
  await SL.shot(app, shots, "03_removed", 1500);
  step("removed");

  const field = await SL.waitFor("new prefix field", () => SL.findById(app, "ArchiveFolders.NewPrefix", { maxElements: 1500 }));
  await app.setValue(field.token, "sl");
  await cua.sleep(500);
  await pickFolder("ArchiveFolders.Add", `${archive}/SL_folder`);
  await waitText("added SL row", "archive/SL_folder");
  out.checks.addedSL = (await hasId("ArchiveFolders.Change.SL")) && await textHas("archive/SL_folder");
  await reveal();
  await SL.shot(app, shots, "04_added_by_picker", 1500);
  step("added");
} else {
  await waitText("restored PT row", "archive/PT_changed");
  out.checks.restoredPT = await textHas("archive/PT_changed");
  out.checks.restoredSL = (await hasId("ArchiveFolders.Change.SL")) && await textHas("archive/SL_folder");
  out.checks.noPN = !(await hasId("ArchiveFolders.Change.PN"));
  await reveal();
  await SL.shot(app, shots, "05_after_relaunch", 1500);
  step("relaunched");
}

out.pass = Object.values(out.checks).every(Boolean);
return out;
