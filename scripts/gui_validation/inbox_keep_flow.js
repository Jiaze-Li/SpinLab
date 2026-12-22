// @use-helpers
// Use the same mixed drop as inbox_discard, but cancel the plan instead of trashing it.
const pid = __PID__;
const shots = "__SHOTS_DIR__";
if (!shots || "__EXPECTED_PHASE__" !== "launch1") throw new Error("Expected launch1 and screenshot directory");
const win = await SL.mainWindow(pid);
const app = await cua.getApp({ pid, windowId: win.window_id });
const valid = ["PN999_SRO110_60deg_123w", "PN999_SRO110_90deg_123w"];
const pending = tree => valid.every(name => tree.includes(name));
await SL.waitFor("mixed drop", async () => {
  const tree = await SL.tree(app, 1500);
  return pending(tree) && tree.includes("stray.log") && tree.includes("Move 4 File(s) to Trash");
}, { timeoutMs: 30000 });
await SL.shot(app, shots, "01_planned", 1500);
await SL.pressById(app, "Inbox.Discarded.Keep", { maxElements: 1500 });
await SL.waitFor("only valid imports remain", async () => {
  const tree = await SL.tree(app, 1500);
  return pending(tree) && !tree.includes("Discarded (not kept)") &&
    !tree.includes("stray.log") && !tree.includes("File(s) to Trash");
});
await SL.shot(app, shots, "02_kept", 1500);
return { pass: true, checks: { planDismissedWithImportsIntact: true } };
