// @use-helpers
// Two launches on the same isolated SampleGalleryTests export.
// Requires explicit __EXPECTED_PHASE__ ("launch1" or "launch2") injected by run_flow.sh / run_session.sh;
// never guesses phase from current data (so 4->4, 5->5, and 5->4 all fail explicitly).
const pid = __PID__;
const shots = "__SHOTS_DIR__";
const vdBounds = "__VD_BOUNDS__";
const expectedPhase = "__EXPECTED_PHASE__";
if (!shots) throw new Error("Set SPINLAB_GUI_SHOTS_DIR");
if (expectedPhase !== "launch1" && expectedPhase !== "launch2") {
  throw new Error(`Invalid or missing expected phase: "${expectedPhase}" (expected "launch1" or "launch2")`);
}

const metrics = { clicks: 0, timingsMs: {}, verifiedWindowBounds: {} };
const t0 = Date.now();
const clickAndCount = async (view, label) => {
  metrics.clicks += 1;
  return SL.press(view, label);
};

const main = await SL.mainWindow(pid, "SpinLabGUITest", 12000);
metrics.verifiedWindowBounds.main = await SL.assertAllWindowsOnVD(pid, vdBounds, "main_window");
const app = await cua.getApp({ pid, windowId: main.window_id });
const batch = async (name) => ((await app.query({ role: "button", name })) || []).find(b => b.label.startsWith(name));
const select = async (name) => {
  if (!await batch(name)) {
    if (!await SL.button(app, "PN")) {
      await clickAndCount(app, "Library");
      await cua.sleep(1200);
      if (!await SL.button(app, "PN") && !await batch(name)) await clickAndCount(app, "Library");
    }
    if (!await batch(name)) await clickAndCount(app, "PN");
  }
  metrics.clicks += 1;
  await app.click((await SL.waitFor(name, () => batch(name))).element_token);
  await SL.shows(app, "SamplePlotsOverview.FormalPlot.");
};
const gallery = async (label) => {
  await clickAndCount(app, "View All");
  const win = await SL.waitFor("gallery window", async () => (await SL.windows(pid)).find(w => w.window_id !== main.window_id && w.bounds.width >= 880));
  metrics.verifiedWindowBounds[label] = await SL.assertAllWindowsOnVD(pid, vdBounds, label);
  if (!win.bounds || win.bounds.width < 880 || win.bounds.height < 400) {
    throw new Error("Invalid gallery window bounds: " + JSON.stringify(win.bounds));
  }
  const view = await cua.getApp({ pid, windowId: win.window_id });
  for (const title of ["Continue in Workbench", "Delete Plot", "Export PDF", "Done"]) {
    await SL.waitFor(title, () => SL.button(view, title));
  }
  return { view, win };
};

await select("PN501");
await SL.shot(app, shots, "sample");
const firstG = await gallery("gallery_first");
const first = firstG.view;
const text = await SL.tree(first);
const has4 = text.includes("4 plots");
const has5 = text.includes("5 plots");
if (!text.includes(".lvm") || text.includes("AHE field loop")) throw new Error("Wrong 3ω provenance");
await SL.shot(first, shots, "gallery");

if (expectedPhase === "launch1") {
  if (!has4 || has5) {
    throw new Error(`Phase mismatch on launch1: expected "4 plots" (got has4=${has4}, has5=${has5})`);
  }
  await clickAndCount(first, "Continue in Workbench");
  await SL.shows(app, "Recommended: replace");
  await SL.shot(app, shots, "threeOmegaWorkbench");
  await clickAndCount(app, "New Plot");
  await SL.shows(app, "Saved a new plot to the Library.");
  metrics.timingsMs.total = Date.now() - t0;
  return { pass: true, phase: "launch1", restart: false, count: 4, pid, window: main.window_id, metrics };
}

// expectedPhase === "launch2"
if (!has5 || has4) {
  throw new Error(`Phase mismatch on launch2: expected "5 plots" (got has4=${has4}, has5=${has5})`);
}
await clickAndCount(first, "Done");
await cua.sleep(700);
await select("PN502");
const secondG = await gallery("gallery_second");
const second = secondG.view;
const loop = await SL.tree(second);
if (!loop.includes("1 plot") || !loop.includes("AHE_10K.dat") || loop.includes(".lvm")) throw new Error("Wrong AHE provenance");
await SL.shot(second, shots, "ahe");
await clickAndCount(second, "Continue in Workbench");
await SL.shows(app, "Recommended: replace");
await SL.shows(app, "AHE field loop");
await SL.shot(app, shots, "aheWorkbench");
metrics.timingsMs.total = Date.now() - t0;
return { pass: true, phase: "launch2", restart: true, count: 5, pid, window: main.window_id, metrics };
