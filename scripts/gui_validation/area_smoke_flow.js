// Smoke flow: every area renders through its AppContext (no missing-environment crash).
// Visits Inbox, Library (+ New Sample sheet), Workbench, Publish and opens the Rules window.
// Run through run_flow.sh (single cua session; __PID__ is substituted).
const PID = __PID__;
const SHOTS_DIR = "__SHOTS_DIR__";
const wins = async () => { const r = await cua.listWindows({pid: PID}); return Array.isArray(r) ? r : (r.windows || []); };
const out = {checks: {}, elements: {}};
const MAIN = (await wins()).find(w => w.title === "SpinLabGUITest").window_id;
const main = await cua.getApp({pid: PID, windowId: MAIN});
const count = async (app) => (await app.getState({include_screenshot: false, max_elements: 600})).tree_markdown.split("\n").length;
for (const area of ["Inbox", "Library", "Workbench", "Publish"]) {
  await main.click({role: "button", name: area}); await cua.sleep(900);
  const alive = (await wins()).some(w => w.window_id === MAIN);
  out.elements[area] = alive ? await count(main) : 0;
  out.checks[area + "Renders"] = alive && out.elements[area] > 20;
}
await main.click({role: "button", name: "Library"}); await cua.sleep(600);
await main.click({role: "button", name: "New Sample"}); await cua.sleep(900);
const sheet = (await wins()).find(w => w.window_id !== MAIN);
out.checks.librarySheetOpens = !!sheet;
if (sheet) {
  const s = await cua.getApp({pid: PID, windowId: sheet.window_id});
  await s.click({role: "button", name: "Cancel"}); await cua.sleep(700);
}
// The Rules window opens from the Inbox operation panel.
await main.click({role: "button", name: "Inbox"}); await cua.sleep(700);
const before = (await wins()).map(w => w.window_id);
await main.click({role: "button", name: "Rules"}); await cua.sleep(1500);
const rules = (await wins()).find(w => !before.includes(w.window_id));
out.rulesWindowTitle = rules ? rules.title : null;
out.checks.rulesWindowRenders = !!rules && (await count(await cua.getApp({pid: PID, windowId: rules.window_id}))) > 10;
out.checks.mainStillAlive = (await wins()).some(w => w.window_id === MAIN);
out.pass = Object.values(out.checks).every(Boolean);
if (SHOTS_DIR) {
  await main.getState({include_screenshot: true, screenshot_out_file: `${SHOTS_DIR}/area_smoke.png`});
  out.screenshot = `${SHOTS_DIR}/area_smoke.png`;
}
return out;
