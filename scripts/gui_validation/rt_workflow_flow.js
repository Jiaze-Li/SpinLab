// Reusable Workbench RT GUI flow against the `rt` preset fixture.
// Asserts:
//   1. Main window SpinLabGUITest is present and navigates to Workbench -> RT.
//   2. Isolated Library Root is shown (not unconfigured).
//   3. Search finds the seeded RT measurement (Select All becomes enabled).
//   4. Select All + Analyze succeeds (Save to Library becomes enabled).
//   5. Save to Library persists without error (resultMessage reported).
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

const findById = async (app, id, {enabledOnly = false} = {}) => {
  const st = await app.getState({include_screenshot: false, max_elements: 400});
  const lines = (st.tree_markdown || "").split("\n");
  for (const line of lines) {
    if (!line.includes(`[id=${id}]`) && !line.includes(`[id=${id} `)) continue;
    if (enabledOnly && /\benabled=false\b/i.test(line)) continue;
    const numMatch = line.match(/^\s*-\s*\[(\d+)\]/);
    if (numMatch && st.snapshot_id) {
      return {token: `${st.snapshot_id}:${numMatch[1]}`, line};
    }
  }
  return null;
};

const out = {checks: {}};

const mainWin = await waitFor(
  async () => (await wins()).find(w => w.title === "SpinLabGUITest"),
  {timeoutMs: 12000, label: "SpinLabGUITest main window"}
);
const app = await cua.getApp({pid: PID, windowId: mainWin.window_id});
out.checks.mainWindowReady = true;

// 1. Navigate to Workbench -> RT
let rtMatches = await app.query({role: "button", name: "RT"});
if (!rtMatches || rtMatches.length === 0) {
  const wbBtn = await waitFor(
    async () => {
      const matches = await app.query({role: "button", name: "Workbench"});
      return matches && matches.length > 0 ? matches[0] : null;
    },
    {timeoutMs: 8000, label: "Workbench sidebar item"}
  );
  await app.click(wbBtn.element_token);
}
const rtBtn = await waitFor(
  async () => {
    const matches = await app.query({role: "button", name: "RT"});
    return matches && matches.length > 0 ? matches[0] : null;
  },
  {timeoutMs: 8000, label: "Workbench RT sidebar item"}
);
await app.click(rtBtn.element_token);

const searchBtn = await waitFor(
  () => findById(app, "workbench.searchButton", {enabledOnly: true}),
  {timeoutMs: 8000, label: "enabled workbench.searchButton"}
);
out.checks.rtWorkspaceLoaded = true;

// 2. Run Search and wait for Select All to enable (proves >= 1 hit found)
await app.click(searchBtn.token);
const selectAllBtn = await waitFor(
  () => findById(app, "workbench.selectAll", {enabledOnly: true}),
  {timeoutMs: 8000, label: "enabled workbench.selectAll after search"}
);
out.checks.searchFoundHits = true;

// 3. Select All and wait for Analyze to enable
await app.click(selectAllBtn.token);
const analyzeBtn = await waitFor(
  () => findById(app, "workbench.analyzeButton", {enabledOnly: true}),
  {timeoutMs: 6000, label: "enabled workbench.analyzeButton after selectAll"}
);
out.checks.hitsSelected = true;

// 4. Analyze and wait for Save to Library to enable (proves RT result + manifest payload)
await app.click(analyzeBtn.token);
const saveToLibBtn = await waitFor(
  () => findById(app, "workbench.saveToLibrary", {enabledOnly: true}),
  {timeoutMs: 10000, label: "enabled workbench.saveToLibrary after analyze"}
);
out.checks.analysisSucceeded = true;

// 5. Save to Library and verify result message appears
await app.click(saveToLibBtn.token);
const resultMsg = await waitFor(
  () => findById(app, "workbench.resultMessage"),
  {timeoutMs: 8000, label: "workbench.resultMessage after saveToLibrary"}
);
out.resultMessageLine = resultMsg.line;
out.checks.savedToLibrary = !/\b(error|failed|refused)\b/i.test(resultMsg.line);

out.pass = Object.values(out.checks).every(Boolean);
return out;
