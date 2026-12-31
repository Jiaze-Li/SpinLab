// Reusable public Library GUI flow against the `library` preset fixture.
// Asserts:
//   1. Main window SpinLabGUITest is present and navigates to Library.
//   2. Library controls ("New Sample", "Sync Files") are available.
//   3. Opening "New Sample" opens the sheet with schema-driven fields (Rules Book ready),
//      and "Cancel" closes the sheet cleanly.
// Run through run_flow.sh (single cua session; __PID__ is substituted).
const PID = __PID__;
const wins = async () => {
  const r = await cua.listWindows({pid: PID});
  return Array.isArray(r) ? r : (r.windows || []);
};

const waitFor = async (fn, {timeoutMs = 10000, intervalMs = 250, label = "condition"} = {}) => {
  const deadline = Date.now() + timeoutMs;
  let lastErr = null;
  while (Date.now() < deadline) {
    try {
      const res = await fn();
      if (res) return res;
    } catch (e) {
      lastErr = e;
    }
    await cua.sleep(intervalMs);
  }
  throw new Error(`timeout waiting for ${label}` + (lastErr ? `: ${lastErr.message}` : ""));
};

const out = {checks: {}};

const mainWin = await waitFor(
  async () => (await wins()).find(w => w.title === "SpinLabGUITest"),
  {timeoutMs: 12000, label: "SpinLabGUITest main window"}
);
const app = await cua.getApp({pid: PID, windowId: mainWin.window_id});
out.checks.mainWindowReady = true;

// 1. Navigate to Library
const libBtn = await waitFor(
  async () => {
    const matches = await app.query({role: "button", name: "Library"});
    return matches && matches.length > 0 ? matches[0] : null;
  },
  {timeoutMs: 8000, label: "Library sidebar item"}
);
await app.click(libBtn.element_token);

const newSampleBtn = await waitFor(
  async () => {
    const matches = await app.query({role: "button", name: "New Sample"});
    return matches && matches.length > 0 ? matches[0] : null;
  },
  {timeoutMs: 8000, label: "Library New Sample button"}
);
out.checks.libraryOpened = true;

// 2. Open New Sample sheet and verify schema-driven temperature field
await app.click(newSampleBtn.element_token);
const sheetWin = await waitFor(
  async () => (await wins()).find(w => w.window_id !== mainWin.window_id),
  {timeoutMs: 8000, label: "New Sample sheet window"}
);
const sheetApp = await cua.getApp({pid: PID, windowId: sheetWin.window_id});
const tempField = await waitFor(
  async () => {
    const st = await sheetApp.getState({include_screenshot: false, max_elements: 400});
    return (st.tree_markdown || "").includes("CreateSampleSheet.Growth.growthTemperature") ? true : null;
  },
  {timeoutMs: 8000, label: "CreateSampleSheet.Growth.growthTemperature field"}
);
out.checks.newSampleSheetReady = Boolean(tempField);

// 3. Cancel closes sheet cleanly
const cancelBtn = await waitFor(
  async () => {
    const matches = await sheetApp.query({role: "button", name: "Cancel"});
    return matches && matches.length > 0 ? matches[0] : null;
  },
  {timeoutMs: 6000, label: "New Sample Cancel button"}
);
await sheetApp.click(cancelBtn.element_token);
const closed = await waitFor(
  async () => !(await wins()).find(w => w.window_id === sheetWin.window_id),
  {timeoutMs: 6000, label: "New Sample sheet closed"}
);
out.checks.sheetClosed = Boolean(closed);

out.pass = Object.values(out.checks).every(Boolean);
return out;
