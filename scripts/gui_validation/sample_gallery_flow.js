// @use-helpers
// Two launches on the same isolated SampleGalleryTests export. First save a new
// 3ω figure; after restart check the new figure and reopen AHE on another sample.
const pid = __PID__;
const shots = "__SHOTS_DIR__";
if (!shots) throw new Error("Set SPINLAB_GUI_SHOTS_DIR");

const metrics = { clicks: 0, timingsMs: {} };
const t0 = Date.now();
const clickAndCount = async (view, label) => {
  metrics.clicks += 1;
  return SL.press(view, label);
};

const main = await SL.mainWindow(pid, "SpinLabGUITest", 12000);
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
const gallery = async () => {
  await clickAndCount(app, "View All");
  const win = await SL.waitFor("gallery window", async () => (await SL.windows(pid)).find(w => w.window_id !== main.window_id && w.bounds.width >= 880));
  const view = await cua.getApp({ pid, windowId: win.window_id });
  for (const title of ["Continue in Workbench", "Delete Plot", "Export PDF", "Done"]) {
    await SL.waitFor(title, () => SL.button(view, title));
  }
  return { view, win };
};

await select("PN501");
await SL.shot(app, shots, "sample");
const firstG = await gallery();
const first = firstG.view;
const text = await SL.tree(first);
const restart = text.includes("5 plots");
if (!restart && !text.includes("4 plots")) throw new Error("Missing saved figures");
if (!text.includes(".lvm") || text.includes("AHE field loop")) throw new Error("Wrong 3ω provenance");
// Added assertion (#529): gallery window must be on-screen with valid non-zero geometry.
if (!firstG.win.bounds || firstG.win.bounds.width < 880 || firstG.win.bounds.height < 400) {
  throw new Error("Invalid gallery window bounds: " + JSON.stringify(firstG.win.bounds));
}
await SL.shot(first, shots, "gallery");
if (restart) {
  await clickAndCount(first, "Done");
  await cua.sleep(700);
  await select("PN502");
  const secondG = await gallery();
  const second = secondG.view;
  const loop = await SL.tree(second);
  if (!loop.includes("1 plot") || !loop.includes("AHE_10K.dat") || loop.includes(".lvm")) throw new Error("Wrong AHE provenance");
  await SL.shot(second, shots, "ahe");
  await clickAndCount(second, "Continue in Workbench");
  await SL.shows(app, "Recommended: replace");
  await SL.shows(app, "AHE field loop");
  await SL.shot(app, shots, "aheWorkbench");
} else {
  await clickAndCount(first, "Continue in Workbench");
  await SL.shows(app, "Recommended: replace");
  await SL.shot(app, shots, "threeOmegaWorkbench");
  await clickAndCount(app, "New Plot");
  await SL.shows(app, "Saved a new plot to the Library.");
}
metrics.timingsMs.total = Date.now() - t0;
return { pass: true, restart, count: restart ? 5 : 4, pid, window: main.window_id, metrics };
