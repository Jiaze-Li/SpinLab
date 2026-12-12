// Workbench speed on the real-size synthetic V2 Library (issue #438), part AFM: Search.
// Needs a fixture whose Library is the one `RealSizeWorkbenchTimingTests` exports (SPINLAB_REAL_SIZE_EXPORT_DIR).
// Timing: screenshot series after the click (see `watch`); the Accessibility tree is not read while waiting.
// screenshots go to SPINLAB_GUI_SHOTS_DIR when set.
// Run through run_flow.sh (single cua session; __PID__ and __SHOTS_DIR__ are substituted).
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

const shot = async (win, name) => {
  if (!SHOTS) return null;
  const r = await cua.call("get_window_state", {
    pid: PID, window_id: win.window_id, include_accessibility_tree: false,
    screenshot_out_file: `${SHOTS}/${name}.png`
  });
  return r.screenshot_file_path || null;
};

const out = {checks: {}, seconds: {}};

const mainWin = await waitFor(
  async () => (await wins()).find(w => w.title === "SpinLabGUITest"),
  {timeoutMs: 12000, label: "SpinLabGUITest main window"}
);
const app = await cua.getApp({pid: PID, windowId: mainWin.window_id});

// Screenshots only (no Accessibility tree: reading it loads the app's main thread). One per `stepMs`; returns the
// milliseconds after `t0` at which each file was written, so the first picture showing the result gives the time to result.
const watch = async (prefix, t0, count, stepMs) => {
  const times = [];
  for (let i = 0; i < count; i++) {
    await shot(mainWin, `${prefix}${String(i).padStart(2, "0")}`);
    times.push(Date.now() - t0);
    const wait = (i + 1) * stepMs - (Date.now() - t0);
    if (wait > 0) await cua.sleep(wait);
  }
  return times;
};

const openWorkflow = async (name) => {
  let matches = await app.query({role: "button", name});
  if (!matches || matches.length === 0) {
    const wb = await waitFor(async () => {
      const m = await app.query({role: "button", name: "Workbench"});
      return m && m.length > 0 ? m[0] : null;
    }, {timeoutMs: 8000, label: "Workbench sidebar item"});
    await app.click(wb.element_token);
  }
  const item = await waitFor(async () => {
    const m = await app.query({role: "button", name});
    return m && m.length > 0 ? m[0] : null;
  }, {timeoutMs: 8000, label: `Workbench ${name} sidebar item`});
  await app.click(item.element_token);
};

const search = async (label, deadlineS) => {
  const searchBtn = await findById(app, "workbench.searchButton", {enabledOnly: true});
  if (!searchBtn) throw new Error("no enabled search button");
  await app.click(searchBtn.token);
  const t0 = Date.now();
  out.searchShotMs = await watch("afm_search_", t0, 30, 1000);
  const st = await app.getState({include_screenshot: false, max_elements: 400});
  out.seconds[`${label}SearchChecked`] = (Date.now() - t0) / 1000;
  const found = (st.tree_markdown || "").match(/Found (\d+) file\(s\)\./);
  out.checks[`${label}SearchDone`] = !!found;
  out[`${label}Found`] = found ? Number(found[1]) : null;
  return st;
};

// AFM: Search timed until the result list is usable.
await openWorkflow("AFM");
await search("afm", 0);

out.pass = Object.values(out.checks).every(Boolean);
return out;
