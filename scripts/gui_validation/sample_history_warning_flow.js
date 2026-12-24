// @use-helpers
// Acceptance for #350: a Sample edit whose history file is damaged is saved, and the page says the history is not.
// Fixture (replay.sh): the `library` preset with an unreadable sample_change_log.json in the Sample's folder and a
// thickness of 12 nm. Metadata such as `device` (D1) cannot be changed from a Sample.
//   1. Change Log says that the history cannot be read (not "No change log records").
//   2. The editor shows `device` as text with a line saying where it is changed (#840), and has a field for the thickness.
//   3. Editing the thickness and saving shows "Saved with a Warning", and the new value stays on the page.
const PID = __PID__;
const SHOTS_DIR = "__SHOTS_DIR__";
if (!SHOTS_DIR) throw new Error("Set SPINLAB_GUI_SHOTS_DIR");
const MAX = 1100;
const TYPED = ".5", NEW_VALUE = "12.5";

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

// 2. What the editor offers. A filled field may show only its value.
await SL.press(main, "Edit");
const editorFields = await SL.waitFor("the thickness field", async () => {
  const fields = [];
  for (const role of ["textfield", "textarea"]) fields.push(...((await main.query({ role })) || []));
  return fields.some(f => f.value === "12" || f.label === "12") ? fields : null;
});
out.checks.metadataHasNoField = !editorFields.some(f => [f.value, f.label].some(v => v === "D1" || v === "device"));
const editor = await SL.tree(main, MAX);
out.checks.metadataShownWithHint = editor.includes("D1") && editor.includes("These values cannot be changed from a Sample");
out.shots.push(await SL.shot(main, SHOTS_DIR, "02_editor"));

// 3. Edit and save.
await SL.typeInto(main, "thickness", f => /"(thickness|12)"/.test(f), TYPED);
await cua.sleep(500);
await SL.press(main, "Save");
const alertWin = await SL.waitFor("a dialog after Save", async () => (await SL.windows(PID)).find(w => w.window_id !== win.window_id));
const alert = await cua.getApp({ pid: PID, windowId: alertWin.window_id });
out.shots.push(await SL.shot(alert, SHOTS_DIR, "03_saved_with_warning"));
const said = await SL.tree(alert, MAX);
for (const text of ["Saved with a Warning", "The Sample is saved, but this change could not be added to its history"])
  if (!said.includes(text)) throw new Error(`the dialog after Save does not say "${text}": ${said.slice(0, 1500)}`);
out.checks.warningSaysSaved = true;
await SL.press(alert, "OK");
await SL.waitFor("saved value", async () => (await SL.button(main, "Edit")) && (await SL.tree(main, MAX)).includes(NEW_VALUE));
out.checks.editKept = true;
out.shots.push(await SL.shot(main, SHOTS_DIR, "04_after_save"));

out.pass = Object.values(out.checks).every(Boolean);
return out;
