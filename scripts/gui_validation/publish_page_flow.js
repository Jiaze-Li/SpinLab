// @use-helpers
// Scripted GUI acceptance for the unified Publish page (#710, #724):
// 1. Review and confirm a waiting authorization request
// 2. Release a held-back update
// 3. Retry a failed topic sync
// 4. Revoke the authorization
const PID = __PID__;
const SHOTS_DIR = "__SHOTS_DIR__";

const out = { checks: {}, shots: [] };
const win = await SL.mainWindow(PID);
const main = await cua.getApp({ pid: PID, windowId: win.window_id });

// Navigate to Publish area.
await SL.press(main, "Publish");
await SL.shows(main, "Authorization request waiting for your confirmation");
out.checks.waitingRequestVisible = true;
if (SHOTS_DIR) out.shots.push(await SL.shot(main, SHOTS_DIR, "01_request_waiting"));

// 1. Review and confirm the waiting request.
await SL.pressById(main, "Publish.ReviewRequestButton");
const sheetWin = await SL.waitFor(
  "confirm authorization sheet",
  async () => (await SL.windows(PID)).find(w => w.window_id !== win.window_id),
  { timeoutMs: 12000 }
);
const sheet = await cua.getApp({ pid: PID, windowId: sheetWin.window_id });
await SL.shows(sheet, "Confirm Research Publish Authorization");
await SL.shows(sheet, "without asking each time");
if (SHOTS_DIR) out.shots.push(await SL.shot(sheet, SHOTS_DIR, "02_confirm_sheet"));
await SL.pressById(sheet, "Publish.ConfirmRequestButton");
await SL.shows(main, "Authorized by you");
out.checks.requestConfirmed = true;
if (SHOTS_DIR) out.shots.push(await SL.shot(main, SHOTS_DIR, "03_authorized"));

// 2. Release a held-back update.
await SL.pressById(main, "Publish.ReleaseTopic.top_gui_held");
const releaseWin = await SL.waitFor(
  "release held update sheet",
  async () => (await SL.windows(PID)).find(w => w.window_id !== win.window_id),
  { timeoutMs: 12000 }
);
const releaseSheet = await cua.getApp({ pid: PID, windowId: releaseWin.window_id });
await SL.shows(releaseSheet, "Release Held-Back Updates");
// Everything that becomes public is on the sheet before it can be released (#742).
for (const marker of ["MARKER_LIMIT", "MARKER_NEXT", "MARKER_EVIDENCE", "0.125"]) await SL.shows(releaseSheet, marker);
out.checks.releasePreviewComplete = true;
if (SHOTS_DIR) out.shots.push(await SL.shot(releaseSheet, SHOTS_DIR, "04_release_sheet"));
await SL.pressById(releaseSheet, "Publish.ConfirmReleaseButton");
await SL.waitFor(
  "release action message",
  async () => await SL.findById(main, "Publish.ResearchActionMessage"),
  { timeoutMs: 15000 }
);
out.checks.heldUpdateReleased = true;

// 3. Retry a failed sync.
await SL.pressById(main, "Publish.RetryTopic.top_gui_failed");
await SL.waitFor(
  "retry action message",
  async () => await SL.findById(main, "Publish.ResearchActionMessage"),
  { timeoutMs: 15000 }
);
out.checks.failedSyncRetried = true;
if (SHOTS_DIR) out.shots.push(await SL.shot(main, SHOTS_DIR, "05_after_retry"));

// 4. Revoke authorization.
await SL.pressById(main, "Publish.RevokeAuthButton");
await SL.shows(main, "Not authorized");
await SL.shows(main, "Already published content stays online");
out.checks.authorizationRevoked = true;
if (SHOTS_DIR) out.shots.push(await SL.shot(main, SHOTS_DIR, "06_revoked"));

out.pass = Object.values(out.checks).every(Boolean);
return out;
