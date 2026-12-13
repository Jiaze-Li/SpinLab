// 3ω plot display-unit acceptance (#412 via #421) against the `3w` preset fixture.
// Asserts, reading every value back from the app's own controls:
//   1. Search finds the 8 seeded 3w sweeps; with the seeded RT curve and device geometry, Analyze runs and the
//      Scaling Law tab reports "up to date".
//   2. Scaling Law defaults: X unit kS²/cm², Y unit mΩ·μm³/V², axis labels carry those units and no "× 10".
//   3. Temperature Dependence defaults: left Y unit μm²/V², right Y unit kS/cm, labels likewise.
//   4. A same-dimension unit change (X: S²/cm²) is accepted and shows in the axis label.
//   5. A wrong-dimension unit ("V") is refused with a stated reason and the field keeps the previous unit.
// Screenshots go to __SHOTS_DIR__ (set SPINLAB_GUI_SHOTS_DIR); each is an artifact for the GUI claim named in its file.
// Run through run_flow.sh (single cua session; __PID__ is substituted).
const PID = __PID__;
const SHOTS = "__SHOTS_DIR__";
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
const treeLines = async (app) => {
  const st = await app.getState({include_screenshot: false, max_elements: 800});
  return {snapshot: st.snapshot_id, lines: (st.tree_markdown || "").split("\n")};
};
const findById = async (app, id, {enabledOnly = false, textIncludes = null} = {}) => {
  const {snapshot, lines} = await treeLines(app);
  for (const line of lines) {
    if (!line.includes(`[id=${id}]`) && !line.includes(`[id=${id} `)) continue;
    if (enabledOnly && /\benabled=false\b/i.test(line)) continue;
    if (textIncludes && !line.includes(textIncludes)) continue;
    const m = line.match(/^\s*-\s*\[(\d+)\]/);
    if (m && snapshot) return {token: `${snapshot}:${m[1]}`, line};
  }
  return null;
};
// The text value of the field with this accessibility id ("" when absent).
const fieldValue = async (app, id) => {
  const {lines} = await treeLines(app);
  const line = lines.find(l => l.includes(`[id=${id} `) || l.includes(`[id=${id}]`));
  const m = line && line.match(/AXTextField = "([^"]*)"/);
  return m ? m[1] : "";
};
const treeHas = async (app, text) => (await treeLines(app)).lines.some(l => l.includes(text));
const treeLineWith = async (app, text) => (await treeLines(app)).lines.find(l => l.includes(text)) || "";
const selectTab = async (app, title) => {
  await app.setValue({role: "popupbutton", name: "Tab"}, title);
  await cua.sleep(2000);
};
const shot = async (win, name) => {
  if (!SHOTS) throw new Error("SPINLAB_GUI_SHOTS_DIR not set");
  const r = await cua.call("get_window_state", {
    pid: PID, window_id: win.window_id, include_accessibility_tree: false,
    screenshot_out_file: `${SHOTS}/${name}.png`
  });
  return r.screenshot_file_path || null;
};
// Text fields: AXPress/set_value do not commit. Click the field in window pixels, retype, press return.
// Query frames are desktop points; the click space is the get_window_state screenshot's pixels.
const typeIntoField = async (app, winId, matcher, text) => {
  const st = await app.getState({max_elements: 5});
  const w = (await wins()).find(x => x.window_id === winId);
  const scale = (st.screenshot_width || w.bounds.width) / w.bounds.width;
  const f = (await app.query({role: "textfield"})).find(matcher);
  if (!f) throw new Error("text field not found");
  await app.click([(f.frame.x + f.frame.w / 2 - w.bounds.x) * scale, (f.frame.y + f.frame.h / 2 - w.bounds.y) * scale]);
  await cua.sleep(250);
  await app.hotkey(["cmd", "a"]);
  await app.typeText(text);
  await app.pressKey("return");
  await cua.sleep(1200);
};

const out = {checks: {}, shots: {}, values: {}};

const mainWin = await waitFor(
  async () => (await wins()).find(w => w.title === "SpinLabGUITest"),
  {timeoutMs: 12000, label: "SpinLabGUITest main window"}
);
const app = await cua.getApp({pid: PID, windowId: mainWin.window_id});

// 1. Workbench -> 3w -> Search -> Select All -> RT curve -> Analyze
const q = async (role, name) => { const m = await app.query({role, name}); return m && m.length ? m[0] : null; };
if (!(await q("button", "3w"))) {
  await app.click((await waitFor(() => q("button", "Workbench"), {label: "Workbench sidebar item"})).element_token);
}
await app.click((await waitFor(() => q("button", "3w"), {label: "3w sidebar item"})).element_token);
const searchBtn = await waitFor(() => findById(app, "workbench.searchButton", {enabledOnly: true}), {label: "enabled search"});
await app.click(searchBtn.token);
const selectAll = await waitFor(() => findById(app, "workbench.selectAll", {enabledOnly: true, textIncludes: "Select All"}), {label: "enabled Select All"});
await app.click(selectAll.token);
out.checks.foundEightSweeps = await treeHas(app, "Found 8 file(s).");
const rtBtn = await waitFor(
  async () => (await treeLines(app)).lines.some(l => l.includes("Selected (8)")) ? findById(app, "controls.specific.auxiliaryInput.rtSelection", {textIncludes: "AXButton"}) : null,
  {label: "RT file button"}
);
await app.click(rtBtn.token);
const rtItem = await waitFor(async () => {
  const {snapshot, lines} = await treeLines(app);
  const line = lines.find(l => l.includes("RT_PN99_0deg_ch1.dat, device=0deg"));
  const m = line && line.match(/\[(\d+)\]/);
  return m ? `${snapshot}:${m[1]}` : null;
}, {label: "RT popover item"});
await app.click(rtItem);
await waitFor(() => treeHas(app, "RT_PN99_0deg_ch1.dat") , {label: "RT chosen"});
const analyze = await waitFor(() => findById(app, "workbench.analyzeButton", {enabledOnly: true}), {label: "enabled Analyze"});
await app.click(analyze.token);
await waitFor(() => findById(app, "workbench.resultMessage", {textIncludes: "Analyzed 8 field-sweep file(s), RT curve loaded."}), {timeoutMs: 20000, label: "analysis result message"});
out.checks.analyzedWithRT = true;

// Scaling Law needs Lxx / Lxy / d. The 3w fixture is the legacy file layout, so the dimensions are typed
// (a Sample device table is read only for standard Datasets). Untouched dimension fields read "0".
await selectTab(app, "Scaling Law");
for (const value of ["200", "50", "20"]) {
  await typeIntoField(app, mainWin.window_id, e => e.value === "0", value);
}
await waitFor(() => treeHas(app, "Scaling Law is up to date."), {timeoutMs: 20000, label: "Scaling Law up to date"});
out.checks.scalingUpToDate = true;

// 2. Scaling Law defaults + Fit Results panel in display units
// Axis unit/label fields now live in the on-plot double-click popover (`plotAxisPopover.*`);
// the Plot Style popover no longer duplicates `controls.plot.axisUnits.*` / `controls.plot.axisLabels.*`.
const X = "plotAxisPopover.axisUnits.x", Y = "plotAxisPopover.axisUnits.y";
const XL = "plotAxisPopover.label.x", YL = "plotAxisPopover.label.y";
out.values.scalingDefault = {
  xUnit: await fieldValue(app, X), yUnit: await fieldValue(app, Y),
  xLabel: await fieldValue(app, XL), yLabel: await fieldValue(app, YL),
  betaLine: await treeLineWith(app, "β (Q_xxz) ="),
  alphaLine: await treeLineWith(app, "α (skew) =")
};
const sd = out.values.scalingDefault;
out.checks.scalingDefaultUnits = sd.xUnit === "kS²/cm²" && sd.yUnit === "mΩ·μm³/V²";
out.checks.scalingDefaultLabels = sd.xLabel.includes("(kS²/cm²)") && sd.yLabel.includes("(mΩ·μm³/V²)");
out.checks.scalingNoTimesTen = ![sd.xLabel, sd.yLabel].some(t => /×\s*10|\\times\s*10|10\^/.test(t));
out.checks.fitPanelDefaultUnits = sd.betaLine.includes("mΩ·μm³/V²") && sd.alphaLine.includes("(mΩ·μm³/V²) / (kS²/cm²)");
out.shots.scalingDefault = await shot(mainWin, "01_scaling_law_default_units");

// 3. Temperature Dependence defaults
await selectTab(app, "T dependence");
const LY = "plotAxisPopover.axisUnits.leftY", RY = "plotAxisPopover.axisUnits.rightY";
out.values.tempDefault = {
  leftUnit: await fieldValue(app, LY), rightUnit: await fieldValue(app, RY),
  leftLabel: await fieldValue(app, "plotAxisPopover.label.leftY"), rightLabel: await fieldValue(app, "plotAxisPopover.label.rightY")
};
const td = out.values.tempDefault;
out.checks.tempDefaultUnits = td.leftUnit === "μm²/V²" && td.rightUnit === "kS/cm";
out.checks.tempDefaultLabels = td.leftLabel.includes("(μm²/V²)") && td.rightLabel.includes("(kS/cm)");
out.checks.tempNoTimesTen = ![td.leftLabel, td.rightLabel].some(t => /×\s*10|\\times\s*10|10\^/.test(t));
out.shots.tempDefault = await shot(mainWin, "02_temperature_dependence_default_units");

// 4. Same-dimension unit change on the Scaling Law x axis
await selectTab(app, "Scaling Law");
await typeIntoField(app, mainWin.window_id, e => e.value === "kS²/cm²", "S²/cm²");
out.values.changed = {
  xUnit: await fieldValue(app, X),
  xLabel: await fieldValue(app, XL),
  alphaLine: await treeLineWith(app, "α (skew) =")
};
out.checks.unitChangeAccepted = out.values.changed.xUnit === "S²/cm²" && out.values.changed.xLabel.includes("(S²/cm²)");
out.checks.fitPanelFollowsChangedUnit = out.values.changed.alphaLine.includes("(mΩ·μm³/V²) / (S²/cm²)");
out.shots.changed = await shot(mainWin, "03_scaling_law_x_unit_changed");

// 5. Wrong-dimension unit: refused with a stated reason naming the active unit, previous unit kept
await typeIntoField(app, mainWin.window_id, e => e.value === "S²/cm²", "V");
out.values.refused = {
  xUnit: await fieldValue(app, X), xLabel: await fieldValue(app, XL),
  reason: await treeLineWith(app, "Dimension mismatch")
};
out.checks.wrongDimensionRefusedWithReason = out.values.refused.reason.includes("cannot convert to S²/cm².");
out.checks.wrongDimensionKeepsPreviousUnit = out.values.refused.xUnit === "S²/cm²" && out.values.refused.xLabel.includes("(S²/cm²)");
out.shots.refused = await shot(mainWin, "04_scaling_law_wrong_dimension_refused");

out.pass = Object.values(out.checks).every(Boolean);
return out;
