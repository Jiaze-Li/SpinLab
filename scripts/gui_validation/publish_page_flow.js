// @use-helpers
// Scripted GUI acceptance for the unified Publish page (#710, #724):
// 1. Review and confirm a waiting authorization request
// 2. Release a held-back update
// 3. Retry a failed topic sync
// 4. Revoke the authorization
// Buttons are pressed by their visible text: on this page the identifier of a card replaces those of the controls in it.
// verify_replay.py checks what was stored and what reached the synthetic remote.
const PID = __PID__;
const SHOTS_DIR = "__SHOTS_DIR__";

const LAST_ERROR = "No publish authorization is confirmed."; // what the app's own try at launch left on the unsent topic

const out = { checks: {}, shots: [] };
const win = await SL.mainWindow(PID);
const main = await cua.getApp({ pid: PID, windowId: win.window_id });

const gone = (text) => SL.waitFor(`"${text}" to disappear`, async () => !(await SL.tree(main)).includes(text), { timeoutMs: 45000, intervalMs: 1000 });

// Navigate to Publish area.
await SL.press(main, "Publish");
await SL.shows(main, "Authorization request waiting for your confirmation");
out.checks.waitingRequestVisible = true;
if (SHOTS_DIR) out.shots.push(await SL.shot(main, SHOTS_DIR, "01_request_waiting"));

// 1. Review and confirm the waiting request.
await SL.press(main, "Review request...");
const sheetWin = await SL.waitFor(
  "confirm authorization sheet",
  async () => (await SL.windows(PID)).find(w => w.window_id !== win.window_id),
  { timeoutMs: 12000 }
);
const sheet = await cua.getApp({ pid: PID, windowId: sheetWin.window_id });
await SL.shows(sheet, "Confirm Research Publish Authorization");
await SL.shows(sheet, "without asking each time");
if (SHOTS_DIR) out.shots.push(await SL.shot(sheet, SHOTS_DIR, "02_confirm_sheet"));
await SL.press(sheet, "Confirm authorization");
await SL.shows(main, "Authorized by you");
out.checks.requestConfirmed = true;
if (SHOTS_DIR) out.shots.push(await SL.shot(main, SHOTS_DIR, "03_authorized"));

// 2. Release a held-back update.
await SL.shows(main, "Kept on this Mac (1)");
await SL.press(main, "Release...");
const releaseWin = await SL.waitFor(
  "release held update sheet",
  async () => (await SL.windows(PID)).find(w => w.window_id !== win.window_id),
  { timeoutMs: 12000 }
);
const releaseSheet = await cua.getApp({ pid: PID, windowId: releaseWin.window_id });
await SL.shows(releaseSheet, "Release Held-Back Updates");
// Everything that becomes public is on the sheet before it can be released (#742).
for (const marker of ["MARKER_LIMIT", "MARKER_NEXT", "MARKER_EVIDENCE", "0.125", "Entered by the agent, not verified"]) await SL.shows(releaseSheet, marker);
out.checks.releasePreviewComplete = true;
if (SHOTS_DIR) out.shots.push(await SL.shot(releaseSheet, SHOTS_DIR, "04_release_sheet"));
await SL.press(releaseSheet, "Release and sync");
await gone("Kept on this Mac (1)");
out.checks.heldUpdateReleased = true;

// 3. Retry a failed sync.
await SL.shows(main, LAST_ERROR);
const retry = ((await main.query({ role: "button", name: "Retry" })) || []).filter(b => b.label === "Retry");
if (retry.length !== 2) throw new Error(`expected 2 Retry buttons, found ${retry.length}`);
await main.click(retry.sort((a, b) => a.frame.y - b.frame.y)[1].element_token); // topics are listed by title: Held, Retried
await gone(LAST_ERROR);
out.checks.failedSyncRetried = true;
if (SHOTS_DIR) out.shots.push(await SL.shot(main, SHOTS_DIR, "05_after_retry"));

// 4. Revoke authorization.
await SL.press(main, "Revoke authorization");
await SL.shows(main, "Not authorized");
await SL.shows(main, "Already published content stays online");
out.checks.authorizationRevoked = true;
if (SHOTS_DIR) out.shots.push(await SL.shot(main, SHOTS_DIR, "06_revoked"));

out.pass = Object.values(out.checks).every(Boolean);
return out;
