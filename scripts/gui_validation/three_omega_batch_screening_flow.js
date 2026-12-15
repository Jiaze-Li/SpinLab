// End-to-end native GUI acceptance for #526 (Round 2):
//   Launch 1: Inbox Apply All (5 deduplicated 123w files across 3 Samples) -> Workbench Measurements
//             2ω/3ω Batch Screening (This Import / Historical / All Merged scope isolation) ->
//             drill down into PN902 at 3ω -> R_AHE vs Device comparison -> save 3ω Plot ->
//             switch Harmonic n=2 -> verify 2ω comparison -> save 2ω Plot.
//   Launch 2 (restart on same fixture): Library -> PN902 -> View All gallery (verify both 2ω & 3ω
//             saved Plots survived restart) -> Continue in Workbench -> verify reopen.
// Records clicks, repeated inputs, cross-page round-trips, timings, and screenshots in __SHOTS_DIR__.
const pid = __PID__;
const shots = "__SHOTS_DIR__";
const vdBounds = "__VD_BOUNDS__";
const expectedPhase = "__EXPECTED_PHASE__";
if (!shots) throw new Error("Set SPINLAB_GUI_SHOTS_DIR");
if (expectedPhase !== "launch1" && expectedPhase !== "launch2") {
  throw new Error(`Invalid or missing expected phase: "${expectedPhase}" (expected "launch1" or "launch2")`);
}

const metrics = { clicks: 0, repeatedInputs: 0, crossPageRoundTrips: 0, timingsMs: {}, verifiedWindowBounds: {} };
const t0 = Date.now();
const mark = (name, start) => { metrics.timingsMs[name] = Date.now() - start; };

const windows = async () => {
  const result = await cua.listWindows({ pid });
  return Array.isArray(result) ? result : (result.windows || []);
};
const wait = async (label, read, timeoutMs = 15000) => {
  const until = Date.now() + timeoutMs;
  while (Date.now() < until) {
    try {
      const value = await read();
      if (value) return value;
    } catch (e) {
      if (/Window outside virtual display|No visible windows|Invalid virtual display/.test(String(e && e.message))) {
        throw e;
      }
    }
    await cua.sleep(300);
  }
  throw new Error("Timeout waiting for: " + label);
};
const treeState = async (view) => view.getState({ include_screenshot: false, max_elements: 1200 });
const tree = async (view) => (await treeState(view)).tree_markdown || "";
const shows = async (view, text, timeoutMs = 15000) => wait(`text "${text}"`, async () => (await tree(view)).includes(text), timeoutMs);
const findById = async (view, id, { enabledOnly = false, prefix = false } = {}) => {
  const st = await treeState(view);
  const lines = (st.tree_markdown || "").split("\n");
  for (const line of lines) {
    const matched = prefix
      ? line.includes(`[id=${id}`)
      : (line.includes(`[id=${id}]`) || line.includes(`[id=${id} `));
    if (!matched) continue;
    if (enabledOnly && /\benabled=false\b/i.test(line)) continue;
    const m = line.match(/^\s*-\s*\[(\d+)\]/);
    if (m && st.snapshot_id) return { token: `${st.snapshot_id}:${m[1]}`, line };
  }
  return null;
};
const button = async (view, label) => (await view.query({ role: "button", name: label })).find(b => b.label === label);
const clickToken = async (view, token) => { metrics.clicks += 1; await view.click(token); };
const press = async (view, label, timeoutMs = 12000) => {
  const b = await wait(`button "${label}"`, () => button(view, label), timeoutMs);
  await clickToken(view, b.element_token);
};
const pressById = async (view, id, timeoutMs = 12000, { prefix = false } = {}) => {
  const item = await wait(`id "${id}"`, () => findById(view, id, { enabledOnly: true, prefix }), timeoutMs);
  await clickToken(view, item.token);
};
const shot = async (view, name) => {
  const state = await view.getState({
    include_screenshot: true, max_elements: 400, screenshot_out_file: `${shots}/${name}.png`
  });
  if (!state.screenshot_file_path) throw new Error("No screenshot for " + name);
  return state.screenshot_file_path;
};

const assertAllWindowsOnVD = async (label) => {
  if (!vdBounds) return [];
  const [dx, dy, dw, dh] = String(vdBounds).split(",").map(Number);
  const ws = (await windows()).filter(w => w.is_on_screen !== false && w.bounds);
  if (ws.length === 0) throw new Error(`No visible windows found while checking VD bounds (${label})`);
  const checked = [];
  for (const w of ws) {
    const b = w.bounds;
    const wx = Number(b.x), wy = Number(b.y), ww = Number(b.width), wh = Number(b.height);
    const desc = `${w.window_id}:${Math.round(wx)},${Math.round(wy)},${Math.round(ww)},${Math.round(wh)}`;
    checked.push(desc);
    if (!(wx >= dx && wy >= dy && (wx + ww) <= (dx + dw) && (wy + wh) <= (dy + dh))) {
      throw new Error(`Window outside virtual display during ${label}: ${desc} not inside ${vdBounds}`);
    }
  }
  metrics.verifiedWindowBounds[label] = checked;
  return checked;
};

const main = await wait("SpinLabGUITest window", async () => (await windows()).find(w => w.title === "SpinLabGUITest"));
await assertAllWindowsOnVD("main_window");
const app = await cua.getApp({ pid, windowId: main.window_id });

// Explicitly enforce expected phase; never guess launch1 vs launch2 from current data.
await press(app, "Inbox");
await cua.sleep(800);
const inboxText = await tree(app);
const hasPending = inboxText.includes("PPMS_20261215_");
if (expectedPhase === "launch1" && !hasPending) {
  throw new Error('Phase mismatch on launch1: expected pending "PPMS_20261215_" files in Inbox');
}
if (expectedPhase === "launch2" && hasPending) {
  throw new Error('Phase mismatch on launch2: expected Inbox empty after launch1, found pending "PPMS_20261215_" files');
}

if (expectedPhase === "launch1") {
  // === LAUNCH 1: Inbox Apply -> Batch Overview (3 scopes) -> 3ω/2ω Workbench -> Save both Plots ===
  let stepStart = Date.now();
  // Confirm target sample and click Apply for each of the 5 pending Round 2 files (each Apply accumulates into This Import).
  const sampleForFile = (text) => {
    if (text.includes("100000") || text.includes("110000")) return "PN901";
    if (text.includes("120000") || text.includes("130000")) return "PN902";
    if (text.includes("140000")) return "PN903";
    return null;
  };
  const fileTokenFor = (text) => {
    for (const tok of ["100000", "110000", "120000", "130000", "140000"]) {
      if (text.includes(`PPMS_20261215_${tok}`)) return `PPMS_20261215_${tok}`;
    }
    return null;
  };
  for (let i = 0; i < 5; i++) {
    const hasPicker = async () => {
      const items = await app.query({ role: "popupbutton" });
      return (items || []).find(x => (x.label || "").includes("Add target sample") || (x.value || "").includes("Add target sample")) || null;
    };
    let picker = await hasPicker();
    if (!picker) {
      const st = await app.getState({ max_elements: 5 });
      const w = (await windows()).find(x => x.window_id === main.window_id);
      const scale = (st.screenshot_width || w.bounds.width) / w.bounds.width;
      metrics.clicks += 1;
      await app.click([380 * scale, 450 * scale]);
      await cua.sleep(500);
      picker = await wait("Add target sample picker", hasPicker, 10000);
    }
    const curTree = await tree(app);
    const sample = sampleForFile(curTree);
    const curTok = fileTokenFor(curTree);
    if (!sample || !curTok) throw new Error(`Could not determine sample/file for pending item #${i}`);
    if (i === 0) await shot(app, "00_inbox_confirm_target");
    const menuItem = await wait(`menu item ${sample}`, async () => {
      const items = (await app.query({ role: "menuitem" })) || [];
      const hit = items.find(x => (x.label || "").startsWith(sample + " /"));
      if (hit) return hit;
      const p = await hasPicker();
      if (p) { metrics.clicks += 1; await app.click(p.element_token); await cua.sleep(300); }
      return null;
    }, 15000);
    metrics.clicks += 1;
    metrics.repeatedInputs += 1;
    await app.click(menuItem.element_token);
    await cua.sleep(350);
    await press(app, "Apply", 12000);
    // Poll until either a confirmation sheet appears (dismiss it) or this file leaves the queue
    await wait(`applied ${curTok}`, async () => {
      const sheetWin = (await windows()).find(w => w.window_id !== main.window_id);
      if (sheetWin) {
        await assertAllWindowsOnVD(`inbox_confirm_sheet_${i}`);
        const sheet = await cua.getApp({ pid, windowId: sheetWin.window_id });
        const btns = (await sheet.query({ role: "button" })) || [];
        const okBtn = btns.find(b => b.label === "Confirm" || b.label === "OK" || (b.label && b.label !== "Cancel"));
        if (okBtn) {
          metrics.clicks += 1;
          await sheet.click(okBtn.element_token);
        } else {
          await app.pressKey("return");
        }
        await cua.sleep(300);
        return false;
      }
      const t = await tree(app);
      return t.includes("No pending files") || !t.includes(curTok);
    }, 20000);
  }
  await shows(app, "No pending files", 15000);
  mark("inboxApply", stepStart);
  await shot(app, "01_inbox_applied");

  // Navigate to Workbench -> Measurements overview
  stepStart = Date.now();
  metrics.crossPageRoundTrips += 1;
  await press(app, "Workbench");
  await shows(app, "2ω / 3ω Batch Screening", 20000);
  await shows(app, "PN902", 15000);
  mark("batchOverviewLoad", stepStart);
  await shot(app, "02_batch_overview_this_import");

  // Verify Historical scope & All (Merged) scope
  const selectScope = async (labelPrefix) => {
    const seg = await wait(`scope "${labelPrefix}"`, async () => {
      const st = await treeState(app);
      const lines = (st.tree_markdown || "").split("\n");
      for (const line of lines) {
        if (!line.includes("AXRadioButton") || !line.includes(labelPrefix)) continue;
        const m = line.match(/^\s*-\s*\[(\d+)\]/);
        if (m && st.snapshot_id) return `${st.snapshot_id}:${m[1]}`;
      }
      return null;
    });
    await clickToken(app, seg);
    await cua.sleep(1000);
  };

  stepStart = Date.now();
  await selectScope("Historical");
  await shows(app, "PN901 - STO(001)", 10000);
  const histTree = await tree(app);
  if (histTree.includes("PN902 - STO(001)")) {
    throw new Error("Historical scope leaked Round 2 sample PN902");
  }
  mark("scopeHistorical", stepStart);
  await shot(app, "03_batch_overview_historical");

  stepStart = Date.now();
  await selectScope("All (Merged)");
  await shows(app, "repeats", 10000);
  await shows(app, "repeats [hi:", 10000);
  mark("scopeMerged", stepStart);
  await shot(app, "04_batch_overview_merged");

  // Return to This Import and drill down into PN902 at 3ω
  await selectScope("This Import");
  await shows(app, "PN902 - STO(001)", 10000);

  stepStart = Date.now();
  metrics.crossPageRoundTrips += 1;
  const open3w = await wait("3ω button for PN902", async () => {
    const btns = (await app.query({ role: "button", name: "3ω" })) || [];
    const byId = btns.find(b => (b.identifier || "").includes("PN902") || (b.ax_identifier || "").includes("PN902"));
    if (byId) return byId;
    // Rows are sorted alphabetically: [0]=PN901, [1]=PN902, [2]=PN903
    return btns.length >= 2 ? btns[1] : null;
  }, 12000);
  await clickToken(app, open3w.element_token);
  await shows(app, "Analyzed 4 field-sweep file(s)", 20000);
  const tabPopup = await wait("Tab popup", async () => {
    const pops = (await app.query({ role: "popupbutton" })) || [];
    return pops.find(p => {
      const v = (p.value || p.label || "").trim();
      return v === "RAHE" || v.startsWith("AHE (") || v.startsWith("RAHE(");
    }) || null;
  }, 10000);
  await clickToken(app, tabPopup.element_token);
  await cua.sleep(300);
  const tabItem = await wait("RAHE(3ω) Dev menuitem", async () => {
    const items = (await app.query({ role: "menuitem" })) || [];
    return items.find(x => (x.label || "").includes("RAHE(3ω) Dev")) || null;
  }, 10000);
  await clickToken(app, tabItem.element_token);
  await cua.sleep(1500);
  mark("workbench3wComparison", stepStart);
  await shot(app, "05_workbench_3w_comparison");

  // Save 3ω comparison formal Plot
  await press(app, "New Plot");
  await shows(app, "Saved a new plot to the Library.", 15000);

  // Switch Harmonic n=2 in place (no re-search, no re-select!)
  stepStart = Date.now();
  const harmPopup = await wait("Harmonic 3ω popup", async () => {
    const pops = (await app.query({ role: "popupbutton" })) || [];
    return pops.find(p => (p.value || "").trim() === "3ω" || (p.label || "").trim() === "3ω") || null;
  }, 10000);
  await clickToken(app, harmPopup.element_token);
  await cua.sleep(300);
  const harm2 = await wait("2ω menuitem", async () => {
    const items = (await app.query({ role: "menuitem" })) || [];
    return items.find(x => (x.label || "").trim() === "2ω") || null;
  }, 10000);
  await clickToken(app, harm2.element_token);
  await cua.sleep(2000);
  await shows(app, "Analyzed 4 field-sweep file(s)", 20000);
  await shows(app, "Recommended: save as a new plot.", 12000);
  const switched2wTree = await tree(app);
  if (switched2wTree.includes("Recommended: replace")) {
    throw new Error("Switching from 3ω to 2ω wrongly recommended replacing the 3ω plot");
  }
  mark("workbench2wSwitch", stepStart);
  await shot(app, "06_workbench_2w_comparison");

  // Save 2ω comparison formal Plot
  await press(app, "New Plot");
  await shows(app, "Saved a new plot to the Library.", 15000);

  metrics.timingsMs.total = Date.now() - t0;
  return { pass: true, phase: "launch1", metrics, pid, window: main.window_id };
} else {
  // === LAUNCH 2 (after restart): Library -> PN902 -> View All -> verify 2 plots -> Continue in Workbench ===
  let stepStart = Date.now();
  const batchBtn = async (name) => (await app.query({ role: "button", name })).find(b => b.label.startsWith(name));
  if (!await batchBtn("PN902")) {
    if (!await button(app, "PN")) {
      await press(app, "Library");
      await cua.sleep(1200);
      if (!await button(app, "PN") && !await batchBtn("PN902")) await press(app, "Library");
    }
    if (!await batchBtn("PN902")) await press(app, "PN");
  }
  await clickToken(app, (await wait("PN902 row", () => batchBtn("PN902"))).element_token);
  await shows(app, "SamplePlotsOverview.FormalPlot.", 12000);
  await press(app, "View All");
  const galWin = await wait("gallery window", async () => (await windows()).find(w => w.window_id !== main.window_id && w.bounds.width >= 800));
  await assertAllWindowsOnVD("gallery_window");
  const gal = await cua.getApp({ pid, windowId: galWin.window_id });
  await shows(gal, "2 plots", 12000);
  mark("galleryAfterRestart", stepStart);
  await shot(gal, "07_gallery_after_restart");

  stepStart = Date.now();
  metrics.crossPageRoundTrips += 1;
  await press(gal, "Continue in Workbench");
  await shows(app, "Recommended: replace", 15000);
  mark("reopenContinue", stepStart);
  await shot(app, "08_reopened_workbench");

  metrics.timingsMs.total = Date.now() - t0;
  return { pass: true, phase: "launch2_restart", metrics, pid, window: main.window_id };
}
