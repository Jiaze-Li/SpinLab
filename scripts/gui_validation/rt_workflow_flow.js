// Reusable Workbench RT GUI flow against the `rt` preset fixture.
// Asserts:
//   1. Main window SpinLabGUITest is present and navigates to Workbench -> RT.
//   2. Search finds the expected 1 seeded RT measurement ("Found 1 measurement" + PN99 hit).
//   3. Select All + Analyze succeeds with 0 warnings ("Warnings (0)") and enables Save Analysis / Save to Library.
//   4. Save to Library positively confirms "Saved to Library.".
//   5. Save Analysis persists a pack ("Save Analysis" transitions to "Update Analysis");
//      clearing and re-running Search -> Select All -> Analyze matches the saved pack ("Update Analysis").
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

const findById = async (app, id, {enabledOnly = false, textIncludes = null} = {}) => {
  const st = await app.getState({include_screenshot: false, max_elements: 400});
  const lines = (st.tree_markdown || "").split("\n");
  for (const line of lines) {
    if (!line.includes(`[id=${id}]`) && !line.includes(`[id=${id} `)) continue;
    if (enabledOnly && /\benabled=false\b/i.test(line)) continue;
    if (textIncludes && !line.includes(textIncludes)) continue;
    const numMatch = line.match(/^\s*-\s*\[(\d+)\]/);
    if (numMatch && st.snapshot_id) {
      return {token: `${st.snapshot_id}:${numMatch[1]}`, line, tree: st.tree_markdown};
    }
  }
  return null;
};

const waitForTreeText = async (app, text, label) => {
  return waitFor(async () => {
    const st = await app.getState({include_screenshot: false, max_elements: 400});
    return (st.tree_markdown || "").includes(text) ? st.tree_markdown : null;
  }, {timeoutMs: 8000, label});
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

// 2. Run Search and positively assert 1 measurement hit for PN99
await app.click(searchBtn.token);
const selectAllBtn = await waitFor(
  () => findById(app, "workbench.selectAll", {enabledOnly: true}),
  {timeoutMs: 8000, label: "enabled workbench.selectAll after search"}
);
out.checks.searchFoundExpectedHit = selectAllBtn.tree.includes("Found 1 measurement") && selectAllBtn.tree.includes("PN99");

// 3. Select All and Analyze -> assert 0 warnings and Save buttons enabled
await app.click(selectAllBtn.token);
const analyzeBtn = await waitFor(
  () => findById(app, "workbench.analyzeButton", {enabledOnly: true}),
  {timeoutMs: 6000, label: "enabled workbench.analyzeButton after selectAll"}
);
await app.click(analyzeBtn.token);
const saveToLibBtn = await waitFor(
  () => findById(app, "workbench.saveToLibrary", {enabledOnly: true}),
  {timeoutMs: 10000, label: "enabled workbench.saveToLibrary after analyze"}
);
out.checks.analysisZeroWarnings = saveToLibBtn.tree.includes("Warnings (0)");
out.checks.analysisSucceeded = true;

// 4. Save to Library and positively assert exact confirmation text
await app.click(saveToLibBtn.token);
const resultMsg = await waitFor(
  () => findById(app, "workbench.resultMessage", {textIncludes: "Saved to Library."}),
  {timeoutMs: 8000, label: "Saved to Library. confirmation"}
);
out.resultMessageLine = resultMsg.line;
out.checks.savedToLibrary = true;

// 5. Save Analysis pack -> verify transition to "Update Analysis" -> Clear -> Re-analyze restores pack match
const saveAnalysisBtn = await waitFor(
  () => findById(app, "workbench.saveAnalysis", {enabledOnly: true, textIncludes: "Save Analysis"}),
  {timeoutMs: 6000, label: "enabled Save Analysis button"}
);
await app.click(saveAnalysisBtn.token);
await waitFor(
  () => findById(app, "workbench.saveAnalysis", {enabledOnly: true, textIncludes: "Update Analysis"}),
  {timeoutMs: 8000, label: "Update Analysis button after saving pack"}
);
out.checks.savedAnalysisPack = true;

const clearBtn = await waitFor(
  () => findById(app, "workbench.clearSearch", {enabledOnly: true}),
  {timeoutMs: 6000, label: "workbench.clearSearch"}
);
await app.click(clearBtn.token);
await waitForTreeText(app, "No Results", "No Results after Clear");

const clearPlotBtn = await waitFor(
  async () => {
    const matches = await app.query({role: "button", name: "Clear Plot"});
    return matches && matches.length > 0 ? matches[0] : null;
  },
  {timeoutMs: 6000, label: "Clear Plot button"}
);
await app.click(clearPlotBtn.element_token);
await waitForTreeText(app, "No Plot", "No Plot after Clear Plot");

const searchBtn2 = await waitFor(
  () => findById(app, "workbench.searchButton", {enabledOnly: true}),
  {timeoutMs: 6000, label: "workbench.searchButton after Clear"}
);
await app.click(searchBtn2.token);
const selectAll2 = await waitFor(
  () => findById(app, "workbench.selectAll", {enabledOnly: true}),
  {timeoutMs: 8000, label: "workbench.selectAll on re-search"}
);
await app.click(selectAll2.token);
const analyze2 = await waitFor(
  () => findById(app, "workbench.analyzeButton", {enabledOnly: true}),
  {timeoutMs: 6000, label: "workbench.analyzeButton on re-search"}
);
await app.click(analyze2.token);
await waitFor(
  () => findById(app, "workbench.saveAnalysis", {enabledOnly: true, textIncludes: "Update Analysis"}),
  {timeoutMs: 10000, label: "Update Analysis restored after re-analyzing"}
);
out.checks.reopenedMatchedSavedPack = true;

out.pass = Object.values(out.checks).every(Boolean);
return out;
