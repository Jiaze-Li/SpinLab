// Library Sample detail pane at the default 1300 pt window, and the move-photo sheet.
// Fixture: two Batches (PN501, PN502), one Sample each, one photo on PN501 (see README). Fresh launch.
// Asserts: header and section actions end inside the window; the sheet offers PN502 and no empty PN501 header.
// Run through run_flow.sh with SPINLAB_GUI_SHOTS_DIR set.
const PID = __PID__;
const wins = async () => { const r = await cua.listWindows({pid: PID}); return Array.isArray(r) ? r : (r.windows || []); };
const waitFor = async (fn, label, timeoutMs = 10000) => {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    const res = await fn();
    if (res) return res;
    await cua.sleep(250);
  }
  throw new Error(`timeout waiting for ${label}`);
};
const out = {checks: {}};
const mainWin = await waitFor(async () => (await wins()).find(w => w.title === "SpinLabGUITest"), "main window");
const app = await cua.getApp({pid: PID, windowId: mainWin.window_id});
const button = async (target, name) => (await target.query({role: "button", name})).find(b => b.label === name);
const press = async name => app.click((await waitFor(() => button(app, name), name)).element_token);
// The first press may only switch area; press again until the Batch tree is open.
await waitFor(async () => {
  if (await button(app, "PN")) return true;
  await press("Library");
  await cua.sleep(1200);
  return false;
}, "PN sidebar row");
await press("PN");
const batch = await waitFor(async () => (await app.query({role: "button", name: "PN501"})).find(b => b.label.startsWith("PN501")), "PN501 row");
await app.click(batch.element_token);
await waitFor(() => button(app, "Add Photos…"), "Add Photos…");
await waitFor(() => button(app, "Move…"), "photo card");

const state = await app.getState({include_screenshot: true, max_elements: 500, screenshot_out_file: "__SHOTS_DIR__/detail.png"});
const right = state.window_bounds.x + state.window_bounds.width;
out.windowWidth = state.window_bounds.width;
out.rightInsets = {};
for (const name of ["Delete", "Edit", "Add Photos…", "Save Notes"]) {
  const b = await waitFor(() => button(app, name), name);
  out.rightInsets[name] = right - (b.frame.x + b.frame.w);
}
out.checks.defaultWidth = out.windowWidth === 1300;
out.checks.actionsInsideWindow = Object.values(out.rightInsets).every(v => v >= 0);

await press("Move…");
const sheetWin = await waitFor(async () => (await wins()).find(w => w.window_id !== mainWin.window_id), "move sheet");
const sheet = await cua.getApp({pid: PID, windowId: sheetWin.window_id});
const sheetTree = await waitFor(async () => {
  const st = await sheet.getState({include_screenshot: true, max_elements: 200, screenshot_out_file: "__SHOTS_DIR__/move_sheet.png"});
  return st.tree_markdown.includes("PN502") ? st.tree_markdown : null;
}, "PN502 target");
// PN501 appears in no row or header: its only Sample already owns the photo.
out.checks.noEmptyBatchHeader = !/"PN501"|\(PN501\)/.test(sheetTree);
out.sheetTree = sheetTree.split("- AXMenuBar")[0].slice(0, 1500);
await sheet.click((await button(sheet, "Cancel")).element_token);
await waitFor(async () => !(await wins()).find(w => w.window_id === sheetWin.window_id), "sheet closed");

out.pass = Object.values(out.checks).every(Boolean);
return out;
