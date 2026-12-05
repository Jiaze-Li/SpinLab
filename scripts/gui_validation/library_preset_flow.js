// Reusable public Library GUI flow against the `library` or `rt` preset fixture.
// Asserts:
//   1. Main window SpinLabGUITest is present and navigates to Library.
//   2. Seeded batch prefix `PN` and batch `PN99` are visible in the Library tree.
//   3. Selecting `PN99` renders the synthetic sample (`PN99`).
// Run through run_flow.sh (single cua session; __PID__ is substituted).
const PID = __PID__;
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

const out = {checks: {}};

const mainWin = await waitFor(
  async () => (await wins()).find(w => w.title === "SpinLabGUITest"),
  {timeoutMs: 12000, label: "SpinLabGUITest main window"}
);
const app = await cua.getApp({pid: PID, windowId: mainWin.window_id});
out.checks.mainWindowReady = true;

// 1. Navigate to Library
const libBtn = await waitFor(
  async () => {
    const matches = await app.query({role: "button", name: "Library"});
    return matches && matches.length > 0 ? matches[0] : null;
  },
  {timeoutMs: 8000, label: "Library sidebar item"}
);
await app.click(libBtn.element_token);
out.checks.libraryOpened = true;

// 2. Expand PN prefix if PN99 is not yet visible, then click PN99
let pn99Matches = await app.query({role: "button", name: "PN99"});
if (!pn99Matches || pn99Matches.length === 0) {
  const pnBtn = await waitFor(
    async () => {
      const matches = await app.query({role: "button", name: "PN"});
      return matches && matches.length > 0 ? matches[0] : null;
    },
    {timeoutMs: 8000, label: "PN prefix sidebar item"}
  );
  await app.click(pnBtn.element_token);
}

const pn99Btn = await waitFor(
  async () => {
    const matches = await app.query({role: "button", name: "PN99"});
    return matches && matches.length > 0 ? matches[0] : null;
  },
  {timeoutMs: 8000, label: "PN99 batch sidebar item"}
);
await app.click(pn99Btn.element_token);
out.checks.batchSelected = true;

// 3. Verify synthetic sample content renders in Library detail
const sampleVisible = await waitFor(
  async () => {
    const st = await app.getState({include_screenshot: false, max_elements: 400});
    return (st.tree_markdown || "").includes("PN99") ? true : null;
  },
  {timeoutMs: 8000, label: "PN99 sample detail in Library"}
);
out.checks.sampleRendered = Boolean(sampleVisible);

out.pass = Object.values(out.checks).every(Boolean);
return out;
