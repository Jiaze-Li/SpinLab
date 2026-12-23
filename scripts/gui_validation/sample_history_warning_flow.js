// @use-helpers
// Acceptance for #350: a Sample edit whose history file is damaged is saved, and the page says the history is not.
// Fixture (replay.sh): the `library` preset with an unreadable sample_change_log.json in the Sample's folder.
//   1. Change Log says that the history cannot be read (not "No change log records").
//   2. Editing the `device` value and saving shows "Saved with a Warning", and the new value stays on the page.
const PID = __PID__;
const SHOTS_DIR = "__SHOTS_DIR__";
if (!SHOTS_DIR) throw new Error("Set SPINLAB_GUI_SHOTS_DIR");
const MAX = 1100;
const NEW_VALUE = "D1-GUI";

const out = { checks: {}, shots: [] };
const win = await SL.mainWindow(PID);
const main = await cua.getApp({ pid: PID, windowId: win.window_id });

// The window (sheet, alert or the main one) that shows a text.
const viewShowing = (text) => SL.waitFor(`window with "${text}"`, async () => {
  for (const w of await SL.windows(PID)) {
    const view = await cua.getApp({ pid: PID, windowId: w.window_id });
    if ((await SL.tree(view, MAX)).includes(text)) return view;
  }
  return null;
});

// The first press may only switch area; press again until the Batch tree is open.
await SL.waitFor("PN sidebar row", async () => {
  if (await SL.button(main, "PN")) return true;
  await SL.press(main, "Library");
  await cua.sleep(1200);
  return false;
});
await SL.press(main, "PN");
const batch = await SL.waitFor("PN99 row", async () =>
  ((await main.query({ role: "button", name: "PN99" })) || []).find(b => b.label.startsWith("PN99")));
await main.click(batch.element_token);

// 1. The damaged history is shown as damaged.
await SL.press(main, "Change Log");
const sheet = await viewShowing("The history of this sample cannot be read");
out.checks.damagedHistoryShown = !(await SL.tree(sheet, MAX)).includes("No change log records");
out.shots.push(await SL.shot(sheet, SHOTS_DIR, "01_history_unreadable"));
await SL.press(sheet, "Close");
await cua.sleep(700);

// 2. Edit and save. A text field commits only after a pixel click, so its frame is read right before the click.
await SL.press(main, "Edit");
const field = await SL.waitFor("device field", async () => {
  for (const role of ["textfield", "textarea"]) {
    const hit = ((await main.query({ role })) || []).find(f => /device/i.test(f.label || ""));
    if (hit) return hit;
  }
  return null;
});
const state = await main.getState({ include_screenshot: true, max_elements: 50 });
const bounds = state.window_bounds;
const scale = (state.screenshot_width || bounds.width) / bounds.width;
await main.click([
  Math.round((field.frame.x + field.frame.w / 2 - bounds.x) * scale),
  Math.round((field.frame.y + field.frame.h / 2 - bounds.y) * scale),
]);
await cua.sleep(250);
await main.hotkey(["cmd", "a"]);
await main.typeText(NEW_VALUE);
await cua.sleep(500);
await SL.press(main, "Save");
const alert = await viewShowing("Saved with a Warning");
out.checks.warningSaysSaved = (await SL.tree(alert, MAX)).includes("The Sample is saved, but this change could not be added to its history");
out.shots.push(await SL.shot(alert, SHOTS_DIR, "02_saved_with_warning"));
await SL.press(alert, "OK");
await SL.waitFor("saved value", async () => (await SL.button(main, "Edit")) && (await SL.tree(main, MAX)).includes(NEW_VALUE));
out.checks.editKept = true;
out.shots.push(await SL.shot(main, SHOTS_DIR, "03_after_save"));

out.pass = Object.values(out.checks).every(Boolean);
return out;
