// Two launches on the same isolated SampleGalleryTests export. First save a new
// 3ω figure; after restart check the new figure and reopen AHE on another sample.
const pid = __PID__;
const shots = "__SHOTS_DIR__";
if (!shots) throw new Error("Set SPINLAB_GUI_SHOTS_DIR");
const windows = async () => {
  const result = await cua.listWindows({pid});
  return Array.isArray(result) ? result : result.windows;
};
const wait = async (label, read) => {
  const until = Date.now() + 12000;
  while (Date.now() < until) {
    const value = await read();
    if (value) return value;
    await cua.sleep(300);
  }
  throw new Error("Missing " + label);
};
const main = await wait("main window", async () => (await windows()).find(w => w.title === "SpinLabGUITest"));
const app = await cua.getApp({pid, windowId: main.window_id});
const button = async (view, label) => (await view.query({role: "button", name: label})).find(b => b.label === label);
const press = async (view, label) => view.click((await wait(label, () => button(view, label))).element_token);
const tree = async view => (await view.getState({include_screenshot: false, max_elements: 1100})).tree_markdown;
const shows = async (view, label) => wait(label, async () => (await tree(view)).includes(label));
const shot = async (view, name) => {
  const state = await view.getState({include_screenshot: true, max_elements: 500, screenshot_out_file: shots + "/" + name + ".png"});
  if (!state.screenshot_file_path) throw new Error("No screenshot for " + name);
};
const batch = async name => (await app.query({role: "button", name})).find(b => b.label.startsWith(name));
const select = async name => {
  if (!await batch(name)) {
    if (!await button(app, "PN")) {
      await press(app, "Library");
      await cua.sleep(1200);
      if (!await button(app, "PN") && !await batch(name)) await press(app, "Library");
    }
    if (!await batch(name)) await press(app, "PN");
  }
  await app.click((await wait(name, () => batch(name))).element_token);
  await shows(app, "SamplePlotsOverview.FormalPlot.");
};
const gallery = async () => {
  await press(app, "View All");
  const win = await wait("gallery window", async () => (await windows()).find(w => w.window_id !== main.window_id && w.bounds.width >= 880));
  const view = await cua.getApp({pid, windowId: win.window_id});
  for (const title of ["Continue in Workbench", "Delete Plot", "Export PDF", "Done"]) {
    await wait(title, () => button(view, title));
  }
  return view;
};
await select("PN501");
await shot(app, "sample");
const first = await gallery();
const text = await tree(first);
const restart = text.includes("5 plots");
if (!restart && !text.includes("4 plots")) throw new Error("Missing saved figures");
if (!text.includes(".lvm") || text.includes("AHE field loop")) throw new Error("Wrong 3ω provenance");
await shot(first, "gallery");
if (restart) {
  await press(first, "Done");
  await cua.sleep(700);
  await select("PN502");
  const second = await gallery();
  const loop = await tree(second);
  if (!loop.includes("1 plot") || !loop.includes("AHE_10K.dat") || loop.includes(".lvm")) throw new Error("Wrong AHE provenance");
  await shot(second, "ahe");
  await press(second, "Continue in Workbench");
  await shows(app, "Recommended: replace");
  await shows(app, "AHE field loop");
  await shot(app, "aheWorkbench");
} else {
  await press(first, "Continue in Workbench");
  await shows(app, "Recommended: replace");
  await shot(app, "threeOmegaWorkbench");
  await press(app, "New Plot");
  await shows(app, "Saved a new plot to the Library.");
}
return {pass: true, restart, count: restart ? 5 : 4, pid, window: main.window_id};
