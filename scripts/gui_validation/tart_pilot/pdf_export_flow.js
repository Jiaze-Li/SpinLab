// @use-helpers
// Pilot-only flow (PR 536): system Save panel + PDF export from the Sample gallery, run inside a Tart guest.
// Fixture: SampleGalleryTests export (same as sample_gallery_flow.js). The shell checks the written PDF afterwards.
const pid = __PID__;
const shots = "__SHOTS_DIR__";
const out = { steps: {}, pid };
const main = await SL.mainWindow(pid, "SpinLabGUITest", 12000);
const app = await cua.getApp({ pid, windowId: main.window_id });
const batch = async (name) => ((await app.query({ role: "button", name })) || []).find(b => b.label.startsWith(name));
if (!await batch("PN501")) {
  if (!await SL.button(app, "PN")) {
    await SL.press(app, "Library"); await cua.sleep(1200);
    if (!await SL.button(app, "PN") && !await batch("PN501")) await SL.press(app, "Library");
  }
  if (!await batch("PN501")) await SL.press(app, "PN");
}
await app.click((await SL.waitFor("PN501", () => batch("PN501"))).element_token);
await SL.shows(app, "SamplePlotsOverview.FormalPlot.");
await SL.press(app, "View All");
const gw = await SL.waitFor("gallery window", async () => (await SL.windows(pid)).find(w => w.window_id !== main.window_id && w.bounds.width >= 880));
const gallery = await cua.getApp({ pid, windowId: gw.window_id });
await SL.waitFor("Export PDF", () => SL.button(gallery, "Export PDF"));
const before = new Set((await SL.windows(pid)).map(w => w.window_id));
// NSSavePanel runs modally, so the AXPress that opens it may report -25204 (cannot complete) although it worked.
try { await SL.press(gallery, "Export PDF"); out.steps.exportPress = "ok"; }
catch (e) { if (!/-25204/.test(String(e && e.message))) throw e; out.steps.exportPress = "ax_-25204_modal"; }
// The NSSavePanel opens either as a new window or as a sheet on the gallery window.
const panelWin = await SL.waitFor("save panel", async () => {
  const ws = await SL.windows(pid);
  const fresh = ws.find(w => !before.has(w.window_id));
  if (fresh) return fresh;
  const t = await SL.tree(gallery, 1500);
  return /\bSave As\b|AXSheet|sheet/i.test(t) && /\bSave\b/.test(t) ? gw : null;
}, { timeoutMs: 15000 });
const panel = await cua.getApp({ pid, windowId: panelWin.window_id });
const ptree = await SL.tree(panel, 1500);
out.steps.panelWindow = { id: panelWin.window_id, title: panelWin.title, bounds: panelWin.bounds, sheet: panelWin.window_id === gw.window_id };
out.steps.panelHasSaveButton = /\bSave\b/.test(ptree);
await SL.shot(panel, shots, "save_panel");
const saveBtn = await SL.waitFor("Save button", () => SL.button(panel, "Save"), { timeoutMs: 8000 });
await panel.click(saveBtn.element_token);
out.steps.savePressed = true;
// Panel must close; a "Replace?" confirmation would be a second system dialog: answer it if present.
const closed = await SL.waitFor("panel closed", async () => {
  const ws = await SL.windows(pid);
  if (panelWin.window_id !== gw.window_id) return ws.some(w => w.window_id === panelWin.window_id && w.is_on_screen !== false) ? null : true;
  const t = await SL.tree(gallery, 1500);
  return /\bSave As\b/.test(t) ? null : true;
}, { timeoutMs: 15000 });
out.steps.panelClosed = !!closed;
await SL.shot(gallery, shots, "after_export");
out.pass = true;
return out;
